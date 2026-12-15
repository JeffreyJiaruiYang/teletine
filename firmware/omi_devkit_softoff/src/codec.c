#include "codec.h"

#include <zephyr/logging/log.h>
#include <zephyr/sys/ring_buffer.h>

#include "config.h"
#include "transport.h"
#include "utils.h"
#ifdef CODEC_OPUS
#include "lib/opus-1.2.1/opus.h"
#endif

LOG_MODULE_REGISTER(codec, CONFIG_LOG_DEFAULT_LEVEL);

//
// Output
//

static volatile codec_callback _callback = NULL;

void set_codec_callback(codec_callback callback)
{
    _callback = callback;
}

//
// Input
//

// Number at capture time, before either queue can overflow. One PDM block
// contains five TB2 frames or ten legacy frames. Only the PDM ISR produces.
#define FRAMES_PER_BLOCK (MIC_BUFFER_SAMPLES / ADAPTIVE_SAMPLES)
BUILD_ASSERT(MIC_BUFFER_SAMPLES % ADAPTIVE_SAMPLES == 0);
struct capture_header {
    uint16_t frame;
    uint16_t session;
    uint16_t ptt;
};
RING_BUF_DECLARE(codec_ring_buf, AUDIO_BUFFER_SAMPLES * 2 + 64);
K_SEM_DEFINE(pcm_ready, 0, 1);

int codec_receive_pcm(int16_t *data, size_t len)
{
    static uint16_t frame;
    struct capture_header header = {frame, audio_session(), audio_ptt()};
    frame += FRAMES_PER_BLOCK;
    if (len != MIC_BUFFER_SAMPLES ||
        ring_buf_space_get(&codec_ring_buf) < sizeof(header) + len * 2) {
        return -ENOSPC;
    }
    ring_buf_put(&codec_ring_buf, (uint8_t *)&header, sizeof(header));
    ring_buf_put(&codec_ring_buf, (uint8_t *)data, len * 2);
    k_sem_give(&pcm_ready);
    return 0;
}

//
// Thread
//

int16_t codec_input_samples[ADAPTIVE_SAMPLES];
uint8_t codec_output_bytes[CODEC_OUTPUT_MAX_BYTES];
#ifdef CONFIG_OMI_DIAG_PCM
K_THREAD_STACK_DEFINE(codec_stack, 20000);
#else
K_THREAD_STACK_DEFINE(codec_stack, 32000);
#endif
static struct k_thread codec_thread;


#if CODEC_OPUS
#if (CONFIG_OPUS_MODE == CONFIG_OPUS_MODE_CELT)
#define OPUS_ENCODER_SIZE 7180
#endif
#if (CONFIG_OPUS_MODE == CONFIG_OPUS_MODE_HYBRID)
#define OPUS_ENCODER_SIZE 10916
#endif
__ALIGN(4)
static uint8_t m_opus_encoder[OPUS_ENCODER_SIZE];
static OpusEncoder *const m_opus_state = (OpusEncoder *) m_opus_encoder;
#endif

static void codec_entry(void *a, void *b, void *c)
{
    int bitrate = CODEC_OPUS_BITRATE;
    while (true) {
        struct capture_header header;
        if (ring_buf_size_get(&codec_ring_buf) < sizeof(header) + MIC_BUFFER_SAMPLES * 2) {
            k_sem_take(&pcm_ready, K_FOREVER);
            continue;
        }
        ring_buf_get(&codec_ring_buf, (uint8_t *)&header, sizeof(header));
        const uint8_t kbps = audio_target_kbps();
        const int samples = kbps ? ADAPTIVE_SAMPLES : CODEC_PACKAGE_SAMPLES;
        const int target = kbps ? kbps * 1000 : CODEC_OPUS_BITRATE;
        if (target != bitrate && opus_encoder_ctl(m_opus_state, OPUS_SET_BITRATE(target)) == OPUS_OK) {
            bitrate = target;
        }
        for (int offset = 0; offset < MIC_BUFFER_SAMPLES; offset += samples) {
            ring_buf_get(&codec_ring_buf, (uint8_t *)codec_input_samples, samples * 2);
            if (header.session != audio_session()) {
                continue;
            }
            // Bound VBR peaks so even one TB2 frame fits the negotiated ATT MTU.
            int size = opus_encode(m_opus_state, codec_input_samples, samples,
                                   codec_output_bytes, kbps ? 116 : CODEC_OUTPUT_MAX_BYTES);
            if (size > 0 && _callback) {
                _callback(codec_output_bytes, size, header.frame + offset / samples,
                          kbps ? (bitrate / 1000) | (header.ptt ? 0x80 : 0) : 0, header.session);
            }
        }
    }
}

int codec_start()
{

// OPUS
#if CODEC_OPUS
    ASSERT_TRUE(opus_encoder_get_size(1) == sizeof(m_opus_encoder));
    ASSERT_TRUE(opus_encoder_init(m_opus_state, 16000, 1, CODEC_OPUS_APPLICATION) == OPUS_OK);
    ASSERT_TRUE(opus_encoder_ctl(m_opus_state, OPUS_SET_BITRATE(CODEC_OPUS_BITRATE)) == OPUS_OK);
    ASSERT_TRUE(opus_encoder_ctl(m_opus_state, OPUS_SET_VBR(CODEC_OPUS_VBR)) == OPUS_OK);
    ASSERT_TRUE(opus_encoder_ctl(m_opus_state, OPUS_SET_VBR_CONSTRAINT(0)) == OPUS_OK);
    ASSERT_TRUE(opus_encoder_ctl(m_opus_state, OPUS_SET_COMPLEXITY(CODEC_OPUS_COMPLEXITY)) == OPUS_OK);
    ASSERT_TRUE(opus_encoder_ctl(m_opus_state, OPUS_SET_SIGNAL(OPUS_SIGNAL_VOICE)) == OPUS_OK);
    ASSERT_TRUE(opus_encoder_ctl(m_opus_state, OPUS_SET_LSB_DEPTH(16)) == OPUS_OK);
    ASSERT_TRUE(opus_encoder_ctl(m_opus_state, OPUS_SET_DTX(0)) == OPUS_OK);
    ASSERT_TRUE(opus_encoder_ctl(m_opus_state, OPUS_SET_INBAND_FEC(0)) == OPUS_OK);
    ASSERT_TRUE(opus_encoder_ctl(m_opus_state, OPUS_SET_PACKET_LOSS_PERC(0)) == OPUS_OK);
#endif

    // Thread
    k_thread_create(&codec_thread,
                    codec_stack,
                    K_THREAD_STACK_SIZEOF(codec_stack),
                    codec_entry,
                    NULL,
                    NULL,
                    NULL,
                    K_PRIO_PREEMPT(4),
                    0,
                    K_NO_WAIT);

    // Success
    return 0;
}
