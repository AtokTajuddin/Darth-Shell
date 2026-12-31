#include <spa/pod/iter.h>
#include <pipewire/pipewire.h>
#include <pipewire/extensions/metadata.h>
#include <spa/param/props.h>
#include <spa/pod/builder.h>
#include <spa/utils/json.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct audio {
    struct pw_main_loop *loop;
    struct pw_context *context;
    struct pw_core *core;
    struct pw_registry *registry;
    struct pw_metadata *metadata;
    struct pw_node *node;
    struct spa_hook registry_hook, metadata_hook, node_hook, core_hook;
    uint32_t metadata_id, node_id;
    char target[256];
    struct { uint32_t id; char name[256]; } sinks[32];
    float volume;
    unsigned channels;
    bool muted, failed;
};

static void on_param(void *data, int seq, uint32_t id, uint32_t index, uint32_t next,
                     const struct spa_pod *param) {
    struct audio *audio = data;
    if (!param || id != SPA_PARAM_Props) return;
    const struct spa_pod_prop *mute = spa_pod_find_prop(param, NULL, SPA_PROP_mute);
    if (mute) spa_pod_get_bool(&mute->value, &audio->muted);
    const struct spa_pod_prop *channels = spa_pod_find_prop(param, NULL, SPA_PROP_channelVolumes);
    float volumes[64];
    unsigned count = channels ? spa_pod_copy_array(&channels->value, SPA_TYPE_Float, volumes, 64) : 0;
    if (count) {
        audio->channels = count;
        float max = 0;
        for (unsigned i = 0; i < count; ++i) if (volumes[i] > max) max = volumes[i];
        audio->volume = max;
    } else {
        const struct spa_pod_prop *volume = spa_pod_find_prop(param, NULL, SPA_PROP_volume);
        if (volume) spa_pod_get_float(&volume->value, &audio->volume);
    }
}

static const struct pw_node_events node_events = {
    .version = PW_VERSION_NODE_EVENTS, .param = on_param,
};

static void select_sink(struct audio *audio) {
    uint32_t id = 0;
    for (unsigned i = 0; i < SPA_N_ELEMENTS(audio->sinks); ++i) {
        if (audio->sinks[i].id && !strcmp(audio->sinks[i].name, audio->target)) {
            id = audio->sinks[i].id;
            break;
        }
    }
    if (id == audio->node_id) return;
    if (audio->node) pw_proxy_destroy((struct pw_proxy *)audio->node);
    audio->node = NULL;
    audio->node_id = 0;
    audio->volume = -1;
    audio->channels = 0;
    audio->muted = false;
    if (!id) return;
    audio->node = pw_registry_bind(audio->registry, id, PW_TYPE_INTERFACE_Node, PW_VERSION_NODE, 0);
    if (!audio->node) return;
    audio->node_id = id;
    pw_node_add_listener(audio->node, &audio->node_hook, &node_events, audio);
    uint32_t props = SPA_PARAM_Props;
    pw_node_subscribe_params(audio->node, &props, 1);
}

static int on_property(void *data, uint32_t subject, const char *key, const char *type, const char *value) {
    struct audio *audio = data;
    if (subject != PW_ID_CORE || (key && strcmp(key, "default.audio.sink"))) return 0;
    audio->target[0] = 0;
    if (value && spa_json_str_object_find(value, strlen(value), "name", audio->target, sizeof(audio->target)) < 0)
        audio->target[0] = 0;
    select_sink(audio);
    return 0;
}

static const struct pw_metadata_events metadata_events = {
    .version = PW_VERSION_METADATA_EVENTS, .property = on_property,
};

static void on_global(void *data, uint32_t id, uint32_t permissions, const char *type,
                      uint32_t version, const struct spa_dict *props) {
    struct audio *audio = data;
    if (!props) return;
    if (!strcmp(type, PW_TYPE_INTERFACE_Metadata)) {
        const char *name = spa_dict_lookup(props, PW_KEY_METADATA_NAME);
        if (!name || strcmp(name, "default") || audio->metadata) return;
        audio->metadata = pw_registry_bind(audio->registry, id, type, PW_VERSION_METADATA, 0);
        if (!audio->metadata) return;
        audio->metadata_id = id;
        pw_metadata_add_listener(audio->metadata, &audio->metadata_hook, &metadata_events, audio);
        return;
    }
    if (strcmp(type, PW_TYPE_INTERFACE_Node)) return;
    const char *media = spa_dict_lookup(props, PW_KEY_MEDIA_CLASS);
    const char *name = spa_dict_lookup(props, PW_KEY_NODE_NAME);
    if (!name || !media || strcmp(media, "Audio/Sink")) return;
    for (unsigned i = 0; i < SPA_N_ELEMENTS(audio->sinks); ++i) {
        if (audio->sinks[i].id) continue;
        audio->sinks[i].id = id;
        snprintf(audio->sinks[i].name, sizeof(audio->sinks[i].name), "%s", name);
        select_sink(audio);
        return;
    }
}

static void on_remove(void *data, uint32_t id) {
    struct audio *audio = data;
    if (audio->metadata && id == audio->metadata_id) {
        pw_proxy_destroy((struct pw_proxy *)audio->metadata);
        audio->metadata = NULL;
        audio->metadata_id = 0;
        audio->target[0] = 0;
    }
    for (unsigned i = 0; i < SPA_N_ELEMENTS(audio->sinks); ++i)
        if (audio->sinks[i].id == id) audio->sinks[i].id = 0;
    select_sink(audio);
}

static const struct pw_registry_events registry_events = {
    .version = PW_VERSION_REGISTRY_EVENTS, .global = on_global, .global_remove = on_remove,
};

static void on_error(void *data, uint32_t id, int seq, int result, const char *message) {
    if (id == PW_ID_CORE) ((struct audio *)data)->failed = true;
}

static const struct pw_core_events core_events = {
    .version = PW_VERSION_CORE_EVENTS, .error = on_error,
};

void darth_audio_destroy(struct audio *audio) {
    if (!audio) return;
    if (audio->node) pw_proxy_destroy((struct pw_proxy *)audio->node);
    if (audio->metadata) pw_proxy_destroy((struct pw_proxy *)audio->metadata);
    if (audio->registry) pw_proxy_destroy((struct pw_proxy *)audio->registry);
    if (audio->core) pw_core_disconnect(audio->core);
    if (audio->context) pw_context_destroy(audio->context);
    if (audio->loop) pw_main_loop_destroy(audio->loop);
    pw_deinit();
    free(audio);
}

struct audio *darth_audio_create(void) {
    struct audio *audio = calloc(1, sizeof(*audio));
    if (!audio) return NULL;
    audio->volume = -1;
    pw_init(NULL, NULL);
    audio->loop = pw_main_loop_new(NULL);
    if (!audio->loop) goto fail;
    audio->context = pw_context_new(pw_main_loop_get_loop(audio->loop), NULL, 0);
    if (!audio->context) goto fail;
    audio->core = pw_context_connect(audio->context, NULL, 0);
    if (!audio->core) goto fail;
    pw_core_add_listener(audio->core, &audio->core_hook, &core_events, audio);
    audio->registry = pw_core_get_registry(audio->core, PW_VERSION_REGISTRY, 0);
    if (!audio->registry) goto fail;
    pw_registry_add_listener(audio->registry, &audio->registry_hook, &registry_events, audio);
    return audio;
fail:
    darth_audio_destroy(audio);
    return NULL;
}

int darth_audio_fd(struct audio *audio) {
    return pw_loop_get_fd(pw_main_loop_get_loop(audio->loop));
}

int darth_audio_dispatch(struct audio *audio) {
    struct pw_loop *loop = pw_main_loop_get_loop(audio->loop);
    pw_loop_enter(loop);
    int result = pw_loop_iterate(loop, 0);
    pw_loop_leave(loop);
    if (result < 0 || audio->failed) return -3;
    if (audio->muted) return -1;
    if (!isfinite(audio->volume) || audio->volume < 0) return -2;
    return (int)roundf(cbrtf(fminf(audio->volume, 8)) * 100);
}

static int send_props(struct audio *audio, const struct spa_pod *pod) {
    if (!audio->node || !pod) return -1;
    int result = pw_node_set_param(audio->node, SPA_PARAM_Props, 0, pod);
    return result < 0 ? result : 0;
}

int darth_audio_step(struct audio *audio, int delta_percent) {
    if (!audio || !audio->node) return -1;
    unsigned channels = audio->channels;
    if (channels == 0) return -1;
    if (channels > 64) channels = 64;
    float current = isfinite(audio->volume) ? fminf(fmaxf(audio->volume, 0.0f), 8.0f) : 0.0f;
    int percent = (int)lroundf(cbrtf(current) * 100.0f) + delta_percent;
    if (percent < 0) percent = 0;
    if (percent > 100) percent = 100;
    float linear = powf((float)percent / 100.0f, 3.0f);
    float volumes[64];
    for (unsigned i = 0; i < channels; ++i) volumes[i] = linear;

    uint8_t buffer[1024];
    struct spa_pod_builder builder = SPA_POD_BUILDER_INIT(buffer, sizeof(buffer));
    struct spa_pod_frame frame;
    spa_pod_builder_push_object(&builder, &frame, SPA_TYPE_OBJECT_Props, SPA_PARAM_Props);
    spa_pod_builder_prop(&builder, SPA_PROP_channelVolumes, 0);
    spa_pod_builder_array(&builder, sizeof(float), SPA_TYPE_Float, channels, volumes);
    struct spa_pod *pod = spa_pod_builder_pop(&builder, &frame);
    int result = send_props(audio, pod);
    if (result < 0) return result;
    audio->volume = linear;
    return 0;
}

int darth_audio_toggle_mute(struct audio *audio) {
    if (!audio || !audio->node) return -1;
    bool mute = !audio->muted;
    uint8_t buffer[256];
    struct spa_pod_builder builder = SPA_POD_BUILDER_INIT(buffer, sizeof(buffer));
    struct spa_pod_frame frame;
    spa_pod_builder_push_object(&builder, &frame, SPA_TYPE_OBJECT_Props, SPA_PARAM_Props);
    spa_pod_builder_prop(&builder, SPA_PROP_mute, 0);
    spa_pod_builder_bool(&builder, mute);
    struct spa_pod *pod = spa_pod_builder_pop(&builder, &frame);
    int result = send_props(audio, pod);
    if (result < 0) return result;
    audio->muted = mute;
    return 0;
}
