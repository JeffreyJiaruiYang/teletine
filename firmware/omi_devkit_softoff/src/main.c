#include <zephyr/kernel.h>
#include <zephyr/logging/log.h>
#include <zephyr/pm/device.h>

#include "button.h"
#include "codec.h"
#include "config.h"
#include "led.h"
#include "mic.h"
#include "sdcard.h"
#include "speaker.h"
#include "storage.h"
#include "transport.h"
#include "usb.h"
#include "utils.h"
#include "wdog_facade.h"

/* ---- 软件开关机（我们加的，见 06-吊坠固件/README.md 第二步）----
 * 按一下 RST 开机，再按一下关机。关机 = nRF52840 的 System OFF（几 µA）。
 * 开/关状态记在芯片 Flash 里（storage_partition 的最后一页，现在没人用）：
 *   每次切换就在这一页里追加写一个 0 字，写了奇数个 = 开，偶数个 = 关；写满才擦一次。
 * 最早用 GPREGRET2 记状态，实测每次按 RST 都会被清掉（多半是 UF2 bootloader），所以改用 Flash。
 * 不是按 RST 引起的启动（刚接电池、USB 上电、看门狗……）一律开机。 */
#include <zephyr/drivers/flash.h>

#define SOFTOFF_PAGE_ADDR 0xF3000u     /* storage_partition 0xEC000–0xF4000 的最后 4 KB */
#define SOFTOFF_PAGE_SIZE 4096u
#define SOFTOFF_WORDS (SOFTOFF_PAGE_SIZE / 4)
static uint32_t softoff_resetreas; /* main() 一开始抓下来，官方 print_reset_reason() 会清掉它 */

static uint32_t softoff_count(void)
{
    const volatile uint32_t *w = (const volatile uint32_t *)SOFTOFF_PAGE_ADDR;
    uint32_t n = 0;
    while (n < SOFTOFF_WORDS && w[n] != 0xFFFFFFFFu) {
        n++;
    }
    return n;
}

static void softoff_append(void)
{
    const struct device *fl = DEVICE_DT_GET(DT_CHOSEN(zephyr_flash_controller));
    uint32_t n = softoff_count();
    uint32_t zero = 0;
    if (n >= SOFTOFF_WORDS) {
        flash_erase(fl, SOFTOFF_PAGE_ADDR, SOFTOFF_PAGE_SIZE);
        n = 0;
    }
    flash_write(fl, SOFTOFF_PAGE_ADDR + n * 4, &zero, 4);
}

static void softoff_blink(void (*led)(bool), int times, int on_ms, int off_ms)
{
    for (int i = 0; i < times; i++) {
        led(true);
        k_msleep(on_ms);
        led(false);
        k_msleep(off_ms);
    }
}

/* 关掉所有引脚的 SENSE（电平唤醒）并清掉锁存，否则 System OFF 会被立刻叫醒 */
static void softoff_disable_wake_pins(void)
{
    for (int i = 0; i < 32; i++) {
        NRF_P0->PIN_CNF[i] &= ~GPIO_PIN_CNF_SENSE_Msk;
    }
    for (int i = 0; i < 16; i++) {
        NRF_P1->PIN_CNF[i] &= ~GPIO_PIN_CNF_SENSE_Msk;
    }
    NRF_P0->LATCH = 0xFFFFFFFF;
    NRF_P1->LATCH = 0xFFFFFFFF;
    NRF_GPIOTE->INTENCLR = 0xFFFFFFFF;
    NRF_POWER->INTENCLR = 0xFFFFFFFF;
    NRF_POWER->EVENTS_USBDETECTED = 0;
    NRF_POWER->EVENTS_USBREMOVED = 0;
    NRF_USBD->INTENCLR = 0xFFFFFFFF;
}

/* 在 led_start() 之后、看门狗和蓝牙启动之前调用 */
static void softoff_check(void)
{
    bool was_on = softoff_count() & 1;
    bool by_rst = softoff_resetreas & POWER_RESETREAS_RESETPIN_Msk;

    if (by_rst && was_on) {
        softoff_append();                  /* 记下"已关机" */
        softoff_blink(set_led_red, 2, 150, 150);   /* 关机回执：红灯快闪两下 */
        set_led_red(false);
        set_led_green(false);
        set_led_blue(false);               /* System OFF 时引脚保持现状，先把灯写灭 */
#ifdef CONFIG_OMI_ENABLE_ACCELEROMETER
        accel_off();                       /* 关掉板载六轴 IMU 供电，避免 System OFF 漏电 */
#endif
        (void)irq_lock();                  /* 锁住中断，别让驱动再把唤醒打开 */
        softoff_disable_wake_pins();
        __DSB();
        NRF_POWER->SYSTEMOFF = 1;
        while (1) {
        }
    }
    if (!was_on) {
        softoff_append();                  /* 记下"已开机" */
    }
    softoff_blink(set_led_blue, 1, 150, 300);   /* 开机回执：蓝灯快闪一下，再走官方开机灯 */
}
#define BOOT_BLINK_DURATION_MS 600
#define BOOT_PAUSE_DURATION_MS 200
#define VBUS_DETECT (1U << 20)
#define WAKEUP_DETECT (1U << 16)
LOG_MODULE_REGISTER(main, CONFIG_LOG_DEFAULT_LEVEL);

static void codec_handler(uint8_t *data, size_t len)
{
    int err = broadcast_audio_packets(data, len);
    if (err) {
        LOG_ERR("Failed to broadcast audio packets: %d", err);
    }
}

static void mic_handler(int16_t *buffer)
{
    int err = codec_receive_pcm(buffer, MIC_BUFFER_SAMPLES);
    if (err) {
        LOG_ERR("Failed to process PCM data: %d", err);
    }
}

void bt_ctlr_assert_handle(char *name, int type)
{
    LOG_INF("Bluetooth assert: %s (type %d)", name ? name : "NULL", type);
}

static void print_reset_reason(void)
{
    uint32_t reas = NRF_POWER->RESETREAS;

    // Clear the reset reason register
    NRF_POWER->RESETREAS = reas;

    if (reas & POWER_RESETREAS_DOG_Msk) {
        printk("Reset by WATCHDOG\n");
    } else if (reas & POWER_RESETREAS_NFC_Msk) {
        printk("Wake up by NFC field detect\n");
    } else if (reas & POWER_RESETREAS_RESETPIN_Msk) {
        printk("Reset by pin-reset\n");
    } else if (reas & POWER_RESETREAS_SREQ_Msk) {
        printk("Reset by soft-reset\n");
    } else if (reas & POWER_RESETREAS_LOCKUP_Msk) {
        printk("Reset by CPU LOCKUP\n");
    } else if (reas) {
        printk("Reset by a different source (0x%08X)\n", reas);
    } else {
        printk("Power-on-reset\n");
    }
}

bool is_connected = false;
bool is_charging = false;
extern bool is_off;
extern bool usb_charge;
static void boot_led_sequence(void)
{
    // Red blink
    set_led_red(true);
    k_msleep(BOOT_BLINK_DURATION_MS);
    set_led_red(false);
    k_msleep(BOOT_PAUSE_DURATION_MS);
    // Green blink
    set_led_green(true);
    k_msleep(BOOT_BLINK_DURATION_MS);
    set_led_green(false);
    k_msleep(BOOT_PAUSE_DURATION_MS);
    // Blue blink
    set_led_blue(true);
    k_msleep(BOOT_BLINK_DURATION_MS);
    set_led_blue(false);
    k_msleep(BOOT_PAUSE_DURATION_MS);
    // All LEDs on
    set_led_red(true);
    set_led_green(true);
    set_led_blue(true);
    k_msleep(BOOT_BLINK_DURATION_MS);
    // All LEDs off
    set_led_red(false);
    set_led_green(false);
    set_led_blue(false);
}

/* 我们改的：运行时 RGB 灯完全不亮（省电，也不扰人）。开机看开机灯，按住说话时亮绿灯，
 * 关机时红灯快闪两下。官方的 set_led_state()（常亮红 / 蓝）保留不用。 */
static void led_heartbeat(void)
{
}

void set_led_state()
{
    // Recording and connected state - BLUE

    if (usb_charge) {
        is_charging = !is_charging;
        if (is_charging) {
            set_led_green(true);
        } else {
            set_led_green(false);
        }
    } else {
        set_led_green(false);
    }
    if (is_off) {
        set_led_red(false);
        set_led_blue(false);
        return;
    }
    if (is_connected) {
        set_led_blue(true);
        set_led_red(false);
        return;
    }

    // Recording but lost connection - RED
    if (!is_connected) {
        set_led_red(true);
        set_led_blue(false);
        return;
    }
}

int main(void)
{
    int err;

    softoff_resetreas = NRF_POWER->RESETREAS;
    // Print and clear reset reason
    print_reset_reason();

    NRF_POWER->DCDCEN = 1;
    NRF_POWER->DCDCEN0 = 1;

    LOG_INF("Booting...\n");

    LOG_INF("Model: %s", CONFIG_BT_DIS_MODEL);
    LOG_INF("Firmware revision: %s", CONFIG_BT_DIS_FW_REV_STR);
    LOG_INF("Hardware revision: %s", CONFIG_BT_DIS_HW_REV_STR);
    // Force QSPI flash into deep sleep mode
    const struct device *flash_dev = DEVICE_DT_GET(DT_NODELABEL(p25q16h));
    if (device_is_ready(flash_dev)) {
        err = pm_device_action_run(flash_dev, PM_DEVICE_ACTION_SUSPEND);
        if (err) {
            LOG_ERR("Failed to suspend QSPI flash: %d", err);
        }
    } else {
        LOG_ERR("QSPI flash device not ready");
    }
    LOG_PRINTK("\n");
    LOG_INF("Initializing LEDs...\n");

    err = led_start();
    if (err) {
        LOG_ERR("Failed to initialize LEDs (err %d)", err);
        return err;
    }

    softoff_check();

    // Run the boot LED sequence
    boot_led_sequence();

    // Initialize watchdog early to catch any freezes during boot
    err = watchdog_init();
    if (err) {
        LOG_WRN("Watchdog init failed (err %d), continuing without watchdog", err);
    }

    // Enable battery
#ifdef CONFIG_OMI_ENABLE_BATTERY
    err = battery_init();
    if (err) {
        LOG_ERR("Battery init failed (err %d)", err);
        return err;
    }

    err = battery_charge_start();
    if (err) {
        LOG_ERR("Battery failed to start (err %d)", err);
        return err;
    }
    LOG_INF("Battery initialized");
#endif

    // Enable button
#ifdef CONFIG_OMI_ENABLE_BUTTON
    err = button_init();
    if (err) {
        LOG_ERR("Failed to initialize Button (err %d)", err);
        return err;
    }
    LOG_INF("Button initialized");
    activate_button_work();
#endif

    // Enable accelerometer (6-axis IMU for fidget-slider fusion detection)
#ifdef CONFIG_OMI_ENABLE_ACCELEROMETER
    err = accel_start();
    if (err) {
        LOG_WRN("Accelerometer init failed (err %d), continuing without IMU", err);
    } else {
        LOG_INF("Accelerometer initialized (100 Hz batched BLE)");
    }
#endif

    // Enable speaker
#ifdef CONFIG_OMI_ENABLE_SPEAKER
    err = speaker_init();
    if (err) {
        LOG_ERR("Speaker failed to start");
        return err;
    }
    LOG_INF("Speaker initialized");
#endif

    // Enable sdcard
#ifdef CONFIG_OMI_ENABLE_OFFLINE_STORAGE
    LOG_PRINTK("\n");
    LOG_INF("Mount SD card...\n");

    err = mount_sd_card();
    if (err) {
        LOG_ERR("Failed to mount SD card (err %d)", err);
        return err;
    }
    k_msleep(500);

    LOG_PRINTK("\n");
    LOG_INF("Initializing storage...\n");

    err = storage_init();
    if (err) {
        LOG_ERR("Failed to initialize storage (err %d)", err);
    }
#endif

    // Enable haptic
#ifdef CONFIG_OMI_ENABLE_HAPTIC
    LOG_PRINTK("\n");
    LOG_INF("Initializing haptic...\n");

    err = init_haptic_pin();
    if (err) {
        LOG_ERR("Failed to initialize haptic pin (err %d)", err);
        return err;
    }
    LOG_INF("Haptic pin initialized");
#endif

    // Enable usb
#ifdef CONFIG_OMI_ENABLE_USB
    LOG_PRINTK("\n");
    LOG_INF("Initializing power supply check...\n");

    err = init_usb();
    if (err) {
        LOG_ERR("Failed to initialize power supply (err %d)", err);
        return err;
    }
#endif

    // Indicate transport initialization
    LOG_PRINTK("\n");
    LOG_INF("Initializing transport...\n");

    set_led_green(true);
    set_led_green(false);

    // Start transport
    int transportErr;
    transportErr = transport_start();
    if (transportErr) {
#if defined(CONFIG_SOC_NRF5340_CPUAPP)
        LOG_ERR("Failed to start transport on App Core (err %d)", transportErr);
#elif defined(CONFIG_SOC_NRF5340_CPUNET)
        LOG_ERR("Failed to start transport on Net Core (err %d)", transportErr);
#else
        LOG_ERR("Failed to start transport (err %d)", transportErr);
#endif
        // Blink green LED to indicate error
        for (int i = 0; i < 5; i++) {
            set_led_green(!gpio_pin_get_dt(&led_green));
            k_msleep(200);
        }
        set_led_green(false);

        return transportErr;
    }

#ifdef CONFIG_OMI_ENABLE_SPEAKER
    play_boot_sound();
#endif

    LOG_PRINTK("\n");
    LOG_INF("Initializing codec...\n");

    set_led_blue(true);

    // Audio codec(opus) callback
    set_codec_callback(codec_handler);
    err = codec_start();
    if (err) {
        LOG_ERR("Failed to start codec: %d", err);
        // Blink blue LED to indicate error
        for (int i = 0; i < 5; i++) {
            set_led_blue(!gpio_pin_get_dt(&led_blue));
            k_msleep(200);
        }
        set_led_blue(false);
        return err;
    }

#ifdef CONFIG_OMI_ENABLE_HAPTIC
    play_haptic_milli(500);
#endif
    set_led_blue(false);

    // Indicate microphone initialization
    LOG_PRINTK("\n");
    LOG_INF("Initializing microphone...\n");

    set_led_red(true);
    set_led_green(true);

    set_mic_callback(mic_handler);
    err = mic_start();
    if (err) {
        LOG_ERR("Failed to start microphone: %d", err);
        // Blink red and green LEDs to indicate error
        for (int i = 0; i < 5; i++) {
            set_led_red(!gpio_pin_get_dt(&led_red));
            set_led_green(!gpio_pin_get_dt(&led_green));
            k_msleep(200);
        }
        set_led_red(false);
        set_led_green(false);
        return err;
    }

    set_led_red(false);
    set_led_green(false);

    // Indicate successful initialization
    LOG_PRINTK("\n");
    LOG_INF("Device initialized successfully\n");

    set_led_blue(true);
    k_msleep(1000);
    set_led_blue(false);

    // Main loop
    LOG_PRINTK("\n");
    LOG_INF("Entering main loop...\n");

    while (1) {
        watchdog_feed();

        led_heartbeat();
        k_msleep(500);
    }

    // Unreachable
    return 0;
}
