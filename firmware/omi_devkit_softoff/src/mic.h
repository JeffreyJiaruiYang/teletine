#ifndef MIC_H
#define MIC_H

#include <stdbool.h>
#include <stdint.h>

typedef void (*mix_handler)(int16_t *);

/**
 * @brief Initialize the Microphone
 *
 * Initializes the Microphone
 *
 * @return 0 if successful, negative errno code if error
 */
int mic_start();
void set_mic_callback(mix_handler _callback);

void mic_off();
void mic_on();
void mic_set_buffer_samples(uint16_t samples);
uint16_t mic_get_buffer_samples(void);
uint16_t mic_last_released_samples(void);
void mic_set_pwr_drive(bool high_drive);
bool mic_get_pwr_drive(void);
#endif
