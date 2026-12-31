#include <systemd/sd-bus.h>
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define NOTIFY_PATH "/org/freedesktop/Notifications"
#define NOTIFY_IFACE "org.freedesktop.Notifications"
#define NOTIFY_CAPACITY 64
#define NOTIFY_ACTIONS 4
#define NOTIFY_DEFAULT_TIMEOUT_MS 5000
#define NOTIFY_MIN_TIMEOUT_MS 100
#define NOTIFY_MAX_TIMEOUT_MS 60000

struct darth_notification {
    uint32_t id;
    char app[64];
    char summary[128];
    char body[256];
    uint8_t urgency;
    uint64_t expire_at_ms;
    uint8_t action_count;
    char action_key[4][32];
    char action_label[4][48];
};

/* Entries are stored in insertion order, index 0 is the oldest retained
   notification. Removing an entry shifts the following entries down so the
   valid index range is always 0 .. count - 1. */
struct notify {
    sd_bus *bus;
    sd_bus_slot *slot;
    struct darth_notification items[NOTIFY_CAPACITY];
    int count;
    uint32_t next_id;
    uint32_t revision;
    int dnd;
};

void darth_notify_destroy(struct notify *state);

static uint64_t now_ms(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) < 0) return 0;
    return (uint64_t)ts.tv_sec * 1000u + (uint64_t)ts.tv_nsec / 1000000u;
}

static void copy_text(char *dst, size_t size, const char *src) {
    if (size == 0) return;
    if (!src) {
        dst[0] = 0;
        return;
    }
    size_t n = strlen(src);
    if (n >= size) n = size - 1;
    memcpy(dst, src, n);
    dst[n] = 0;
}

static void bump(struct notify *state) {
    state->revision += 1;
}

static int find_index(struct notify *state, uint32_t id) {
    for (int i = 0; i < state->count; ++i)
        if (state->items[i].id == id) return i;
    return -1;
}

static void remove_at(struct notify *state, int index) {
    if (index < 0 || index >= state->count) return;
    for (int i = index; i + 1 < state->count; ++i)
        state->items[i] = state->items[i + 1];
    state->count -= 1;
    memset(&state->items[state->count], 0, sizeof(state->items[0]));
}

static void emit_closed(struct notify *state, uint32_t id, uint32_t reason) {
    if (!state->bus) return;
    sd_bus_emit_signal(state->bus, NOTIFY_PATH, NOTIFY_IFACE, "NotificationClosed", "uu", id, reason);
}

static void emit_action(struct notify *state, uint32_t id, const char *key) {
    if (!state->bus) return;
    sd_bus_emit_signal(state->bus, NOTIFY_PATH, NOTIFY_IFACE, "ActionInvoked", "us", id, key);
}

/* Drain the bus without blocking so queued replies and signals are written. */
static void flush_bus(struct notify *state) {
    if (!state->bus) return;
    int r;
    do r = sd_bus_process(state->bus, NULL); while (r > 0);
    if (r < 0) {
        state->slot = sd_bus_slot_unref(state->slot);
        state->bus = sd_bus_unref(state->bus);
    }
}

static uint64_t expiry_for(int32_t timeout, uint64_t now) {
    if (timeout == 0) return 0;
    int32_t ms = timeout < 0 ? NOTIFY_DEFAULT_TIMEOUT_MS : timeout;
    if (ms < NOTIFY_MIN_TIMEOUT_MS) ms = NOTIFY_MIN_TIMEOUT_MS;
    if (ms > NOTIFY_MAX_TIMEOUT_MS) ms = NOTIFY_MAX_TIMEOUT_MS;
    return now + (uint64_t)ms;
}

static void parse_hints(sd_bus_message *m, struct darth_notification *entry) {
    if (sd_bus_message_enter_container(m, 'a', "{sv}") < 0) return;
    for (;;) {
        int r = sd_bus_message_enter_container(m, 'e', "sv");
        if (r <= 0) break;
        const char *key = NULL;
        if (sd_bus_message_read(m, "s", &key) < 0) {
            sd_bus_message_skip(m, NULL);
            sd_bus_message_exit_container(m);
            break;
        }
        char type = 0;
        const char *sig = NULL;
        if (sd_bus_message_peek_type(m, &type, &sig) >= 0 && type == 'v' &&
            sd_bus_message_enter_container(m, 'v', sig) >= 0) {
            int consumed = 0;
            if (key && !strcmp(key, "urgency")) {
                if (!strcmp(sig, "y")) {
                    uint8_t value = 1;
                    if (sd_bus_message_read(m, "y", &value) > 0) {
                        entry->urgency = value > 2 ? 2 : value;
                        consumed = 1;
                    }
                } else if (!strcmp(sig, "i")) {
                    int32_t value = 1;
                    if (sd_bus_message_read(m, "i", &value) > 0) {
                        entry->urgency = value < 0 ? 0 : (value > 2 ? 2 : (uint8_t)value);
                        consumed = 1;
                    }
                } else if (!strcmp(sig, "u")) {
                    uint32_t value = 1;
                    if (sd_bus_message_read(m, "u", &value) > 0) {
                        entry->urgency = value > 2 ? 2 : (uint8_t)value;
                        consumed = 1;
                    }
                }
            }
            /* Unread variant payloads must be skipped before leaving the container. */
            if (!consumed) sd_bus_message_skip(m, NULL);
            sd_bus_message_exit_container(m);
        }
        sd_bus_message_exit_container(m);
    }
    sd_bus_message_exit_container(m);
}

static int method_notify(sd_bus_message *m, void *data, sd_bus_error *error) {
    struct notify *state = data;
    (void)error;
    const char *app = "", *icon = "", *summary = "", *body = "";
    uint32_t replaces = 0;
    int32_t timeout = -1;
    int r = sd_bus_message_read(m, "susss", &app, &replaces, &icon, &summary, &body);
    if (r < 0) return r;

    struct darth_notification entry;
    memset(&entry, 0, sizeof(entry));
    entry.urgency = 1;
    copy_text(entry.app, sizeof(entry.app), app);
    copy_text(entry.summary, sizeof(entry.summary), summary);
    copy_text(entry.body, sizeof(entry.body), body);

    r = sd_bus_message_enter_container(m, 'a', "s");
    if (r < 0) return r;
    for (;;) {
        const char *key = NULL;
        r = sd_bus_message_read(m, "s", &key);
        if (r < 0) return r;
        if (r == 0) break;
        const char *label = NULL;
        r = sd_bus_message_read(m, "s", &label);
        if (r < 0) return r;
        if (r == 0) return -EINVAL;
        if (entry.action_count < NOTIFY_ACTIONS) {
            int slot = entry.action_count++;
            copy_text(entry.action_key[slot], sizeof(entry.action_key[slot]), key);
            copy_text(entry.action_label[slot], sizeof(entry.action_label[slot]), label);
        }
    }
    r = sd_bus_message_exit_container(m);
    if (r < 0) return r;

    parse_hints(m, &entry);

    r = sd_bus_message_read(m, "i", &timeout);
    if (r < 0) return r;

    uint64_t now = now_ms();
    entry.expire_at_ms = expiry_for(timeout, now);

    int index = replaces != 0 ? find_index(state, replaces) : -1;
    if (index >= 0) {
        entry.id = state->items[index].id;
        state->items[index] = entry;
        bump(state);
        return sd_bus_reply_method_return(m, "u", entry.id);
    }

    if (state->count >= NOTIFY_CAPACITY) {
        uint32_t oldest = state->items[0].id;
        remove_at(state, 0);
        emit_closed(state, oldest, 2);
    }

    state->next_id += 1;
    if (state->next_id == 0) state->next_id = 1;
    entry.id = state->next_id;
    state->items[state->count++] = entry;
    bump(state);
    /* DND is stored here; the caller reads it when deciding to surface popups. */
    return sd_bus_reply_method_return(m, "u", entry.id);
}

static int method_close(sd_bus_message *m, void *data, sd_bus_error *error) {
    struct notify *state = data;
    (void)error;
    uint32_t id = 0;
    int r = sd_bus_message_read(m, "u", &id);
    if (r < 0) return r;
    int index = find_index(state, id);
    if (index >= 0) {
        emit_closed(state, id, 2);
        remove_at(state, index);
        bump(state);
    }
    return sd_bus_reply_method_return(m, NULL);
}

static int method_capabilities(sd_bus_message *m, void *data, sd_bus_error *error) {
    (void)data;
    (void)error;
    sd_bus_message *reply = NULL;
    int r = sd_bus_message_new_method_return(m, &reply);
    if (r < 0) return r;
    r = sd_bus_message_open_container(reply, 'a', "s");
    if (r >= 0) r = sd_bus_message_append(reply, "s", "body");
    if (r >= 0) r = sd_bus_message_append(reply, "s", "actions");
    if (r >= 0) r = sd_bus_message_append(reply, "s", "persistence");
    if (r >= 0) r = sd_bus_message_close_container(reply);
    if (r >= 0) r = sd_bus_send(sd_bus_message_get_bus(m), reply, NULL);
    sd_bus_message_unref(reply);
    return r < 0 ? r : 1;
}

static int method_server_information(sd_bus_message *m, void *data, sd_bus_error *error) {
    (void)data;
    (void)error;
    return sd_bus_reply_method_return(m, "ssss", "Darth Shell", "darth", "0.1", "1.2");
}

static const sd_bus_vtable notify_vtable[] = {
    SD_BUS_VTABLE_START(0),
    SD_BUS_METHOD("Notify", "susssasa{sv}i", "u", method_notify, SD_BUS_VTABLE_UNPRIVILEGED),
    SD_BUS_METHOD("CloseNotification", "u", "", method_close, SD_BUS_VTABLE_UNPRIVILEGED),
    SD_BUS_METHOD("GetCapabilities", "", "as", method_capabilities, SD_BUS_VTABLE_UNPRIVILEGED),
    SD_BUS_METHOD("GetServerInformation", "", "ssss", method_server_information, SD_BUS_VTABLE_UNPRIVILEGED),
    SD_BUS_SIGNAL("NotificationClosed", "uu", 0),
    SD_BUS_SIGNAL("ActionInvoked", "us", 0),
    SD_BUS_VTABLE_END
};

struct notify *darth_notify_create(void) {
    struct notify *state = calloc(1, sizeof(*state));
    if (!state) return NULL;
    if (sd_bus_open_user(&state->bus) < 0) goto fail;
    sd_bus_set_exit_on_disconnect(state->bus, 0);
    if (sd_bus_add_object_vtable(state->bus, &state->slot, NOTIFY_PATH, NOTIFY_IFACE,
                                 notify_vtable, state) < 0) goto fail;
    const char *name = getenv("DARTH_NOTIFY_BUS_NAME");
    if (!name || !*name) name = NOTIFY_IFACE;
    /* A request result <= 0 means the name was not acquired (taken or queued). */
    if (sd_bus_request_name(state->bus, name, 0) <= 0) goto fail;
    return state;
fail:
    darth_notify_destroy(state);
    return NULL;
}

void darth_notify_destroy(struct notify *state) {
    if (!state) return;
    state->slot = sd_bus_slot_unref(state->slot);
    state->bus = sd_bus_unref(state->bus);
    free(state);
}

int darth_notify_fd(struct notify *state) {
    if (!state || !state->bus) return -1;
    return sd_bus_get_fd(state->bus);
}

int darth_notify_dispatch(struct notify *state, uint32_t *revision) {
    if (!state) return -EINVAL;
    int result = 0;
    if (state->bus) {
        do result = sd_bus_process(state->bus, NULL); while (result > 0);
        if (result < 0) {
            state->slot = sd_bus_slot_unref(state->slot);
            state->bus = sd_bus_unref(state->bus);
        }
    } else {
        result = -ENOTCONN;
    }
    if (revision) *revision = state->revision;
    return result < 0 ? result : 0;
}

int darth_notify_count(struct notify *state) {
    return state ? state->count : 0;
}

int darth_notify_get(struct notify *state, int index, struct darth_notification *out) {
    if (!state || !out || index < 0 || index >= state->count) return -EINVAL;
    *out = state->items[index];
    return 0;
}

int darth_notify_dismiss(struct notify *state, uint32_t id) {
    if (!state) return -EINVAL;
    int index = find_index(state, id);
    if (index < 0) return -ENOENT;
    emit_closed(state, id, 2);
    remove_at(state, index);
    bump(state);
    flush_bus(state);
    return 0;
}

int darth_notify_invoke(struct notify *state, uint32_t id, int action_index) {
    if (!state) return -EINVAL;
    int index = find_index(state, id);
    if (index < 0) return -ENOENT;
    struct darth_notification *entry = &state->items[index];
    if (action_index < 0 || action_index >= (int)entry->action_count) return -EINVAL;
    char key[sizeof(entry->action_key[0])];
    memcpy(key, entry->action_key[action_index], sizeof(key));
    key[sizeof(key) - 1] = 0;
    emit_action(state, id, key);
    emit_closed(state, id, 2);
    remove_at(state, index);
    bump(state);
    flush_bus(state);
    return 0;
}

void darth_notify_set_dnd(struct notify *state, int on) {
    if (!state) return;
    on = on ? 1 : 0;
    if (state->dnd == on) return;
    state->dnd = on;
    bump(state);
}

int darth_notify_dnd(struct notify *state) {
    return state ? state->dnd : 0;
}

int darth_notify_expire(struct notify *state, uint64_t now, uint32_t *revision) {
    if (!state) return -EINVAL;
    int removed = 0;
    int i = 0;
    while (i < state->count) {
        struct darth_notification *entry = &state->items[i];
        if (entry->expire_at_ms != 0 && entry->expire_at_ms <= now) {
            uint32_t id = entry->id;
            emit_closed(state, id, 1);
            remove_at(state, i);
            bump(state);
            removed += 1;
        } else {
            i += 1;
        }
    }
    if (removed > 0) flush_bus(state);
    if (revision) *revision = state->revision;
    return removed;
}

uint32_t darth_notify_revision(struct notify *state) {
    return state ? state->revision : 0;
}
