// Error code descriptions, from hs_config.h (hs_error_code_description).

const Map<int, String> hsErrorCodeDescriptions = {
  // Sampling errors (1-9)
  1:
      'Buffer overflow - format: E1_<port_idx><lost_samples>. <port_idx>: '
      'Extension port index [ASCII, decimal, 1 char]. <lost_samples>: Number '
      'of lost samples [ASCII, decimal, 8 chars]',
  2:
      'Bus comm. error - format: E2_<port_idx>. <port_idx>: Extension port '
      'index [ASCII, decimal, 1 char]',

  // Configuration command errors (10-19)
  10: 'Command not recognized.',
  11: 'Currently not accepting configuration command.',
  12: 'The command is only accepted in the config.txt file.',
  13: 'The command is not accepted while logging to the SD card.',
  14: 'The command is not accepted while sampling.',

  // Extension board error (20-29)
  20: 'Extension port not initialized.',
  21: 'Extension board not enabled.',

  // USB errors (30-39)
  30: 'USB CDC RX buffer overflow.',
  31: 'USB MSC active.',

  // Data errors (40-49)
  40: 'Data file could not be created, ffat file creating failed.',
  41: 'Data file could not be created, because USB MSC is active.',

  // System errors (50-59)
  50: 'Time not formatted correctly.',
  51: 'Date not formatted correctly.',

  // ADC errors (60-69)
  60:
      'Buffer overflow - format: E60_<port_idx><adc_idx><ain_idx>. '
      '<port_idx>: Extension port index [ASCII, decimal, 1 char]. <adc_idx>: '
      'ADC index, 0 or 1 for ADC0 and ADC1, respectively. [ASCII, '
      'hexadecimal]. <ain_idx>: ADC input index (ain). [ASCII, hexadecimal]',
};
