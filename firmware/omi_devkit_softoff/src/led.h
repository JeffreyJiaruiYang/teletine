#ifndef LED_H
#define LED_H

#include <zephyr/drivers/gpio.h>
#include <zephyr/kernel.h>

static const struct gpio_dt_spec led_red = GPIO_DT_SPEC_GET(DT_ALIAS(led0), gpios);
static const struct gpio_dt_spec led_green = GPIO_DT_SPEC_GET(DT_ALIAS(led1), gpios);
static const struct gpio_dt_spec led_blue = GPIO_DT_SPEC_GET(DT_ALIAS(led2), gpios);

/**
 * @brief Initialize the LEDs
 *
 * Initializes the LEDs
 *
 * @return 0 if successful, negative errno code if error
 */
int led_start();
void set_led_red(bool on);
void set_led_green(bool on);
void set_led_blue(bool on);

/* 32 kHz hardware PWM (NRF_PWM0) for smooth breathing animations.
 * r/g/b in 0..255; calling led_pwm_stop() disables PWM (0 uA) and returns pins to GPIO. */
void led_pwm_set(uint8_t r, uint8_t g, uint8_t b);
void led_pwm_stop(void);

/* Sleek single ice-blue breathing swell (~0.9 s) played once on power-on. */
void led_boot_animation(void);

/* 关机：纯红渐暗一次（~0.8 s），和 bootloader 的红闪区分开 */
void led_shutdown_animation(void);

#endif