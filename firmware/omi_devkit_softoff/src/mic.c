#include "mic.h"

#include <haly/nrfy_gpio.h>
#include <zephyr/device.h>
#include <zephyr/drivers/gpio.h>
#include <zephyr/kernel.h>
#include <zephyr/logging/log.h>

#include "config.h"
#include "led.h"
#include "nrfx_clock.h"
#include "nrfx_pdm.h"
#include "utils.h"

LOG_MODULE_REGISTER(mic, CONFIG_LOG_DEFAULT_LEVEL);

//
// Port of this code: https://github.com/Seeed-Studio/Seeed_Arduino_Mic/blob/master/src/hardware/nrf52840_adc.cpp
//

static int16_t _buffer_0[MIC_BUFFER_SAMPLES];
static int16_t _buffer_1[MIC_BUFFER_SAMPLES];
static volatile uint16_t _active_buf_samples = MIC_BUFFER_SAMPLES;
static volatile uint16_t _buf0_samples = MIC_BUFFER_SAMPLES;
static volatile uint16_t _buf1_samples = MIC_BUFFER_SAMPLES;
static volatile uint16_t _last_released_samples = MIC_BUFFER_SAMPLES;
static volatile bool _pwr_high_drive = false;
static volatile uint8_t _next_buffer_index = 0;
static volatile mix_handler _callback = NULL;

static void pdm_irq_handler(nrfx_pdm_evt_t const *event)
{
    // Ignore error (how to handle?)
    if (event->error) {
        LOG_ERR("PDM error: %d", event->error);
        return;
    }

    // Assign buffer
    if (event->buffer_requested) {
        LOG_DBG("Audio buffer requested");
        uint16_t n = _active_buf_samples;
        if (n < 160) n = 160;
        if (n > MIC_BUFFER_SAMPLES) n = MIC_BUFFER_SAMPLES;
        if (_next_buffer_index == 0) {
            _buf0_samples = n;
            nrfx_pdm_buffer_set(_buffer_0, n);
            _next_buffer_index = 1;
        } else {
            _buf1_samples = n;
            nrfx_pdm_buffer_set(_buffer_1, n);
            _next_buffer_index = 0;
        }
    }

    // Release buffer
    if (event->buffer_released) {
        LOG_DBG("Audio buffer requested");
        _last_released_samples = (event->buffer_released == _buffer_0) ? _buf0_samples : _buf1_samples;
        if (_callback) {
            _callback(event->buffer_released);
        }
    }
}

int mic_start()
{

    // Start the high frequency clock
    if (!nrf_clock_hf_is_running(NRF_CLOCK, NRF_CLOCK_HFCLK_HIGH_ACCURACY)) {
        nrf_clock_task_trigger(NRF_CLOCK, NRF_CLOCK_TASK_HFCLKSTART);
    }

    // Configure PDM
    nrfx_pdm_config_t pdm_config = NRFX_PDM_DEFAULT_CONFIG(PDM_CLK_PIN, PDM_DIN_PIN);
    pdm_config.gain_l = MIC_GAIN;
    pdm_config.gain_r = MIC_GAIN;
    pdm_config.interrupt_priority = MIC_IRC_PRIORITY;
    pdm_config.clock_freq = NRF_PDM_FREQ_1280K;
    pdm_config.mode = NRF_PDM_MODE_MONO;
    pdm_config.edge = NRF_PDM_EDGE_LEFTFALLING;
    pdm_config.ratio = NRF_PDM_RATIO_80X;
    IRQ_DIRECT_CONNECT(PDM_IRQn, 5, nrfx_pdm_irq_handler, 0); // IMPORTANT!
    if (nrfx_pdm_init(&pdm_config, pdm_irq_handler) != NRFX_SUCCESS) {
        LOG_ERR("Audio unable to initialize PDM");
        return -1;
    }

    // Power on Mic (default S0S1 standard drive; can be switched via mic_set_pwr_drive)
    mic_set_pwr_drive(false);
    nrfy_gpio_pin_set(PDM_PWR_PIN);

    // Start PDM
    if (nrfx_pdm_start() != NRFX_SUCCESS) {
        LOG_ERR("Audio unable to start PDM");
        return -1;
    }

    LOG_INF("Audio microphone started");
    return 0;
}

void set_mic_callback(mix_handler callback)
{
    _callback = callback;
}

void mic_off()
{
    nrfy_gpio_pin_clear(PDM_PWR_PIN);
}

void mic_on()
{
    nrfy_gpio_pin_set(PDM_PWR_PIN);
}

void mic_set_buffer_samples(uint16_t samples)
{
    if (samples < 160) samples = 160;
    if (samples > MIC_BUFFER_SAMPLES) samples = MIC_BUFFER_SAMPLES;
    _active_buf_samples = samples;
}

uint16_t mic_get_buffer_samples(void)
{
    return _active_buf_samples;
}

uint16_t mic_last_released_samples(void)
{
    return _last_released_samples;
}

void mic_set_pwr_drive(bool high_drive)
{
    _pwr_high_drive = high_drive;
    nrfy_gpio_cfg(PDM_PWR_PIN,
                  NRF_GPIO_PIN_DIR_OUTPUT,
                  NRF_GPIO_PIN_INPUT_DISCONNECT,
                  NRF_GPIO_PIN_NOPULL,
                  high_drive ? NRF_GPIO_PIN_H0H1 : NRF_GPIO_PIN_S0S1,
                  NRF_GPIO_PIN_NOSENSE);
}

bool mic_get_pwr_drive(void)
{
    return _pwr_high_drive;
}
