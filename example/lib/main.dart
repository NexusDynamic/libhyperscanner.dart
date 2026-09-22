// A minimal smoke test app for package:libhyperscanner: connect to a
// Hyperscanner (native serial on desktop, WebSerial in the browser), start
// sampling and show the sample rate of each port.
//
//   flutter run -d linux     (or macos / windows)
//   flutter run -d chrome    (WebSerial: Chrome or Edge)

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:libhyperscanner/libhyperscanner.dart';

void main() => runApp(const MaterialApp(home: SmokeTestPage()));

class SmokeTestPage extends StatefulWidget {
  const SmokeTestPage({super.key});

  @override
  State<SmokeTestPage> createState() => _SmokeTestPageState();
}

class _SmokeTestPageState extends State<SmokeTestPage> {
  final provider = SerialPortProvider.platform();
  List<SerialPortInfo> ports = [];
  HyperscannerSession? session;
  String status = '';
  final Map<int, int> counts = {};
  final Map<int, double> rates = {};
  Timer? rateTimer;
  final List<String> log = [];

  @override
  void initState() {
    super.initState();
    if (provider.isSupported) _refresh();
  }

  Future<void> _refresh() async {
    final found = await provider.listPorts();
    setState(() => ports = found);
  }

  Future<void> _request() async {
    // WebSerial: must run in response to a click.
    final port = await provider.requestPort();
    if (port != null) await _connect(port);
  }

  Future<void> _connect(SerialPortInfo port) async {
    setState(() => status = 'Connecting to ${port.id}...');
    try {
      final s = await HyperscannerSession.connect(await provider.open(port));
      s.samples.listen(
        (b) => counts[b.portIdx] = (counts[b.portIdx] ?? 0) + b.length,
      );
      s.events.listen(
        (e) => switch (e) {
          HsDeviceErrorEvent() || HsCorruptSamples() => _log('$e'),
          _ => null,
        },
        onError: (Object e) => _log('Error: $e'),
      );
      unawaited(s.done.then((_) => mounted ? setState(_disconnected) : null));
      setState(() {
        session = s;
        status = 'Connected to ${port.id}';
      });
    } catch (e) {
      setState(() => status = 'Failed: $e');
    }
  }

  void _log(String line) => setState(() {
    log.insert(0, line);
    if (log.length > 50) log.removeLast();
  });

  Future<void> _toggleSampling() async {
    final s = session!;
    if (s.isSampling) {
      await s.stopSampling();
      rateTimer?.cancel();
    } else {
      counts.clear();
      await s.startSampling();
      var last = DateTime.now();
      rateTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        final now = DateTime.now();
        final secs = now.difference(last).inMilliseconds / 1000;
        last = now;
        setState(() {
          for (final e in counts.entries) {
            rates[e.key] = e.value / secs;
          }
          counts.clear();
        });
      });
    }
    setState(() {});
  }

  void _disconnected() {
    rateTimer?.cancel();
    session = null;
    rates.clear();
    status = 'Disconnected';
  }

  @override
  void dispose() {
    rateTimer?.cancel();
    session?.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = session;
    return Scaffold(
      appBar: AppBar(title: const Text('libhyperscanner smoke test')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (!provider.isSupported)
            const Text('Serial ports are not supported on this platform.'),
          Text(status),
          if (s == null) ...[
            Wrap(
              spacing: 8,
              children: [
                if (provider.requiresUserSelection)
                  FilledButton(
                    onPressed: _request,
                    child: const Text('Choose serial port'),
                  ),
                OutlinedButton(
                  onPressed: _refresh,
                  child: const Text('Refresh'),
                ),
              ],
            ),
            for (final p in ports)
              ListTile(
                title: Text(p.id),
                subtitle: Text(p.description),
                trailing: p.isHyperscanner == true
                    ? const Icon(Icons.check)
                    : null,
                onTap: () => _connect(p),
              ),
          ] else ...[
            Text(
              'Hyperscanner #${s.config.device.deviceNumber}, firmware '
              '${s.config.device.firmwareVersion}, battery '
              '${s.config.device.latestBatteryMillivolts ?? '?'} mV',
            ),
            Wrap(
              spacing: 8,
              children: [
                FilledButton(
                  onPressed: _toggleSampling,
                  child: Text(
                    s.isSampling ? 'Stop sampling' : 'Start sampling',
                  ),
                ),
                OutlinedButton(
                  onPressed: s.close,
                  child: const Text('Disconnect'),
                ),
              ],
            ),
            for (final port in s.config.enabledPorts)
              ListTile(
                title: Text('Port ${port.portIdx}: ${port.dataType}'),
                subtitle: Text(
                  '${port.nChannels} channels, ${port.samplingRate} Hz configured',
                ),
                trailing: Text(
                  '${(rates[port.portIdx] ?? 0).toStringAsFixed(0)} Hz',
                ),
              ),
            Text('Corrupt samples: ${s.corruptSampleCount}'),
          ],
          const Divider(),
          for (final line in log)
            Text(line, style: const TextStyle(fontSize: 12)),
        ],
      ),
    );
  }
}
