// Test-only reference against the installed PipeWire/SPA headers.
#include <pipewire/pipewire.h>
#include <spa/param/audio/raw-utils.h>
#include <stddef.h>
#include <stdio.h>

_Static_assert(PW_STREAM_STATE_ERROR == -1, "PW_STREAM_STATE_ERROR");
_Static_assert(PW_STREAM_STATE_UNCONNECTED == 0, "PW_STREAM_STATE_UNCONNECTED");
_Static_assert(PW_STREAM_STATE_CONNECTING == 1, "PW_STREAM_STATE_CONNECTING");
_Static_assert(PW_STREAM_STATE_PAUSED == 2, "PW_STREAM_STATE_PAUSED");
_Static_assert(PW_STREAM_STATE_STREAMING == 3, "PW_STREAM_STATE_STREAMING");
_Static_assert(PW_DIRECTION_INPUT == 0, "PW_DIRECTION_INPUT");
_Static_assert(PW_DIRECTION_OUTPUT == 1, "PW_DIRECTION_OUTPUT");
_Static_assert(PW_STREAM_FLAG_AUTOCONNECT == 1, "PW_STREAM_FLAG_AUTOCONNECT");
_Static_assert(PW_STREAM_FLAG_MAP_BUFFERS == 4, "PW_STREAM_FLAG_MAP_BUFFERS");
_Static_assert(PW_STREAM_FLAG_RT_PROCESS == 16, "PW_STREAM_FLAG_RT_PROCESS");
_Static_assert(PW_VERSION_STREAM_EVENTS == 2, "PW_VERSION_STREAM_EVENTS");
_Static_assert(PW_ID_ANY == 0xffffffffu, "PW_ID_ANY");
_Static_assert(SPA_AUDIO_CHANNEL_MONO == 2, "SPA_AUDIO_CHANNEL_MONO");
_Static_assert(SPA_AUDIO_CHANNEL_FL == 3, "SPA_AUDIO_CHANNEL_FL");
_Static_assert(SPA_AUDIO_CHANNEL_FR == 4, "SPA_AUDIO_CHANNEL_FR");
_Static_assert(SPA_AUDIO_CHANNEL_FC == 5, "SPA_AUDIO_CHANNEL_FC");
_Static_assert(SPA_AUDIO_CHANNEL_LFE == 6, "SPA_AUDIO_CHANNEL_LFE");
_Static_assert(SPA_AUDIO_CHANNEL_SL == 7, "SPA_AUDIO_CHANNEL_SL");
_Static_assert(SPA_AUDIO_CHANNEL_SR == 8, "SPA_AUDIO_CHANNEL_SR");
_Static_assert(SPA_AUDIO_CHANNEL_RL == 12, "SPA_AUDIO_CHANNEL_RL");
_Static_assert(SPA_AUDIO_CHANNEL_RR == 13, "SPA_AUDIO_CHANNEL_RR");


size_t lenore_pw_layout(unsigned type, unsigned member) {
    // Struct ids must match the type order in pw_reference.zig.
    switch (type) {
    case 0: {
        const size_t values[] = {
            sizeof(struct pw_stream_events),
            _Alignof(struct pw_stream_events),
            offsetof(struct pw_stream_events,
            version),
            offsetof(struct pw_stream_events,
            destroy),
            offsetof(struct pw_stream_events,
            state_changed),
            offsetof(struct pw_stream_events,
            control_info),
            offsetof(struct pw_stream_events,
            io_changed),
            offsetof(struct pw_stream_events,
            param_changed),
            offsetof(struct pw_stream_events,
            add_buffer),
            offsetof(struct pw_stream_events,
            remove_buffer),
            offsetof(struct pw_stream_events,
            process),
            offsetof(struct pw_stream_events,
            drained),
            offsetof(struct pw_stream_events,
            command),
            offsetof(struct pw_stream_events,
            trigger_done),
        };
        return member < sizeof(values) / sizeof(values[0]) ? values[member] : (size_t)-1;
    }
    case 1: {
        const size_t values[] = {
            sizeof(struct pw_buffer),
            _Alignof(struct pw_buffer),
            offsetof(struct pw_buffer,
            buffer),
            offsetof(struct pw_buffer,
            user_data),
            offsetof(struct pw_buffer,
            size),
            offsetof(struct pw_buffer,
            requested),
            offsetof(struct pw_buffer,
            time),
        };
        return member < sizeof(values) / sizeof(values[0]) ? values[member] : (size_t)-1;
    }
    case 2: {
        const size_t values[] = {
            sizeof(struct spa_buffer),
            _Alignof(struct spa_buffer),
            offsetof(struct spa_buffer,
            n_metas),
            offsetof(struct spa_buffer,
            n_datas),
            offsetof(struct spa_buffer,
            metas),
            offsetof(struct spa_buffer,
            datas),
        };
        return member < sizeof(values) / sizeof(values[0]) ? values[member] : (size_t)-1;
    }
    case 3: {
        const size_t values[] = {
            sizeof(struct spa_data),
            _Alignof(struct spa_data),
            offsetof(struct spa_data,
            type),
            offsetof(struct spa_data,
            flags),
            offsetof(struct spa_data,
            fd),
            offsetof(struct spa_data,
            mapoffset),
            offsetof(struct spa_data,
            maxsize),
            offsetof(struct spa_data,
            data),
            offsetof(struct spa_data,
            chunk),
        };
        return member < sizeof(values) / sizeof(values[0]) ? values[member] : (size_t)-1;
    }
    case 4: {
        const size_t values[] = {
            sizeof(struct spa_chunk),
            _Alignof(struct spa_chunk),
            offsetof(struct spa_chunk,
            offset),
            offsetof(struct spa_chunk,
            size),
            offsetof(struct spa_chunk,
            stride),
            offsetof(struct spa_chunk,
            flags),
        };
        return member < sizeof(values) / sizeof(values[0]) ? values[member] : (size_t)-1;
    }
    case 5: {
        const size_t values[] = {
            sizeof(struct spa_fraction),
            _Alignof(struct spa_fraction),
            offsetof(struct spa_fraction,
            num),
            offsetof(struct spa_fraction,
            denom),
        };
        return member < sizeof(values) / sizeof(values[0]) ? values[member] : (size_t)-1;
    }
    case 6: {
        const size_t values[] = {
            sizeof(struct pw_time),
            _Alignof(struct pw_time),
            offsetof(struct pw_time,
            now),
            offsetof(struct pw_time,
            rate),
            offsetof(struct pw_time,
            ticks),
            offsetof(struct pw_time,
            delay),
            offsetof(struct pw_time,
            queued),
            offsetof(struct pw_time,
            buffered),
            offsetof(struct pw_time,
            queued_buffers),
            offsetof(struct pw_time,
            avail_buffers),
            offsetof(struct pw_time,
            size),
        };
        return member < sizeof(values) / sizeof(values[0]) ? values[member] : (size_t)-1;
    }
    case 7: {
        const size_t values[] = {
            sizeof(struct spa_dict_item),
            _Alignof(struct spa_dict_item),
            offsetof(struct spa_dict_item,
            key),
            offsetof(struct spa_dict_item,
            value),
        };
        return member < sizeof(values) / sizeof(values[0]) ? values[member] : (size_t)-1;
    }
    case 8: {
        const size_t values[] = {
            sizeof(struct spa_dict),
            _Alignof(struct spa_dict),
            offsetof(struct spa_dict,
            flags),
            offsetof(struct spa_dict,
            n_items),
            offsetof(struct spa_dict,
            items),
        };
        return member < sizeof(values) / sizeof(values[0]) ? values[member] : (size_t)-1;
    }
    default: return (size_t)-1;
    }
}

size_t lenore_pw_format(void *data, size_t capacity, uint32_t rate,
                       const uint32_t *positions, uint32_t channels) {
    struct spa_audio_info_raw info = { .format = SPA_AUDIO_FORMAT_F32P,
        .rate = rate, .channels = channels };
    memcpy(info.position, positions, channels * sizeof(uint32_t));
    struct spa_pod_builder builder = SPA_POD_BUILDER_INIT(data, capacity);
    struct spa_pod *pod = spa_format_audio_raw_build(&builder, SPA_PARAM_EnumFormat, &info);
    return SPA_POD_SIZE(pod);
}

// Compile with -DLENORE_LAYOUT_PROBE to print the same measurements compared
// by Zig. No PipeWire library is needed for this reference.
#ifdef LENORE_LAYOUT_PROBE
int main(void) {
    printf("pw_stream_events.sizeof=%zu\n", lenore_pw_layout(0, 0));
    printf("pw_stream_events.alignof=%zu\n", lenore_pw_layout(0, 1));
    printf("pw_stream_events.version=%zu\n", lenore_pw_layout(0, 2));
    printf("pw_stream_events.destroy=%zu\n", lenore_pw_layout(0, 3));
    printf("pw_stream_events.state_changed=%zu\n", lenore_pw_layout(0, 4));
    printf("pw_stream_events.control_info=%zu\n", lenore_pw_layout(0, 5));
    printf("pw_stream_events.io_changed=%zu\n", lenore_pw_layout(0, 6));
    printf("pw_stream_events.param_changed=%zu\n", lenore_pw_layout(0, 7));
    printf("pw_stream_events.add_buffer=%zu\n", lenore_pw_layout(0, 8));
    printf("pw_stream_events.remove_buffer=%zu\n", lenore_pw_layout(0, 9));
    printf("pw_stream_events.process=%zu\n", lenore_pw_layout(0, 10));
    printf("pw_stream_events.drained=%zu\n", lenore_pw_layout(0, 11));
    printf("pw_stream_events.command=%zu\n", lenore_pw_layout(0, 12));
    printf("pw_stream_events.trigger_done=%zu\n", lenore_pw_layout(0, 13));
    printf("pw_buffer.sizeof=%zu\n", lenore_pw_layout(1, 0));
    printf("pw_buffer.alignof=%zu\n", lenore_pw_layout(1, 1));
    printf("pw_buffer.buffer=%zu\n", lenore_pw_layout(1, 2));
    printf("pw_buffer.user_data=%zu\n", lenore_pw_layout(1, 3));
    printf("pw_buffer.size=%zu\n", lenore_pw_layout(1, 4));
    printf("pw_buffer.requested=%zu\n", lenore_pw_layout(1, 5));
    printf("pw_buffer.time=%zu\n", lenore_pw_layout(1, 6));
    printf("spa_buffer.sizeof=%zu\n", lenore_pw_layout(2, 0));
    printf("spa_buffer.alignof=%zu\n", lenore_pw_layout(2, 1));
    printf("spa_buffer.n_metas=%zu\n", lenore_pw_layout(2, 2));
    printf("spa_buffer.n_datas=%zu\n", lenore_pw_layout(2, 3));
    printf("spa_buffer.metas=%zu\n", lenore_pw_layout(2, 4));
    printf("spa_buffer.datas=%zu\n", lenore_pw_layout(2, 5));
    printf("spa_data.sizeof=%zu\n", lenore_pw_layout(3, 0));
    printf("spa_data.alignof=%zu\n", lenore_pw_layout(3, 1));
    printf("spa_data.type=%zu\n", lenore_pw_layout(3, 2));
    printf("spa_data.flags=%zu\n", lenore_pw_layout(3, 3));
    printf("spa_data.fd=%zu\n", lenore_pw_layout(3, 4));
    printf("spa_data.mapoffset=%zu\n", lenore_pw_layout(3, 5));
    printf("spa_data.maxsize=%zu\n", lenore_pw_layout(3, 6));
    printf("spa_data.data=%zu\n", lenore_pw_layout(3, 7));
    printf("spa_data.chunk=%zu\n", lenore_pw_layout(3, 8));
    printf("spa_chunk.sizeof=%zu\n", lenore_pw_layout(4, 0));
    printf("spa_chunk.alignof=%zu\n", lenore_pw_layout(4, 1));
    printf("spa_chunk.offset=%zu\n", lenore_pw_layout(4, 2));
    printf("spa_chunk.size=%zu\n", lenore_pw_layout(4, 3));
    printf("spa_chunk.stride=%zu\n", lenore_pw_layout(4, 4));
    printf("spa_chunk.flags=%zu\n", lenore_pw_layout(4, 5));
    printf("spa_fraction.sizeof=%zu\n", lenore_pw_layout(5, 0));
    printf("spa_fraction.alignof=%zu\n", lenore_pw_layout(5, 1));
    printf("spa_fraction.num=%zu\n", lenore_pw_layout(5, 2));
    printf("spa_fraction.denom=%zu\n", lenore_pw_layout(5, 3));
    printf("pw_time.sizeof=%zu\n", lenore_pw_layout(6, 0));
    printf("pw_time.alignof=%zu\n", lenore_pw_layout(6, 1));
    printf("pw_time.now=%zu\n", lenore_pw_layout(6, 2));
    printf("pw_time.rate=%zu\n", lenore_pw_layout(6, 3));
    printf("pw_time.ticks=%zu\n", lenore_pw_layout(6, 4));
    printf("pw_time.delay=%zu\n", lenore_pw_layout(6, 5));
    printf("pw_time.queued=%zu\n", lenore_pw_layout(6, 6));
    printf("pw_time.buffered=%zu\n", lenore_pw_layout(6, 7));
    printf("pw_time.queued_buffers=%zu\n", lenore_pw_layout(6, 8));
    printf("pw_time.avail_buffers=%zu\n", lenore_pw_layout(6, 9));
    printf("pw_time.size=%zu\n", lenore_pw_layout(6, 10));
    printf("spa_dict_item.sizeof=%zu\n", lenore_pw_layout(7, 0));
    printf("spa_dict_item.alignof=%zu\n", lenore_pw_layout(7, 1));
    printf("spa_dict_item.key=%zu\n", lenore_pw_layout(7, 2));
    printf("spa_dict_item.value=%zu\n", lenore_pw_layout(7, 3));
    printf("spa_dict.sizeof=%zu\n", lenore_pw_layout(8, 0));
    printf("spa_dict.alignof=%zu\n", lenore_pw_layout(8, 1));
    printf("spa_dict.flags=%zu\n", lenore_pw_layout(8, 2));
    printf("spa_dict.n_items=%zu\n", lenore_pw_layout(8, 3));
    printf("spa_dict.items=%zu\n", lenore_pw_layout(8, 4));
    return 0;
}
#endif
