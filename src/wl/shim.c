#include <wayland-client.h>
#include <stdlib.h>
#include <linux/input-event-codes.h>
#include <wlr-layer-shell-unstable-v1-client-protocol.h>

const struct wl_interface *darth_iface_wl_registry(void) { return &wl_registry_interface; }
const struct wl_interface *darth_iface_wl_compositor(void) { return &wl_compositor_interface; }
const struct wl_interface *darth_iface_wl_shm(void) { return &wl_shm_interface; }
const struct wl_interface *darth_iface_wl_output(void) { return &wl_output_interface; }
const struct wl_interface *darth_iface_wl_surface(void) { return &wl_surface_interface; }
const struct wl_interface *darth_iface_wl_buffer(void) { return &wl_buffer_interface; }
const struct wl_interface *darth_iface_wl_callback(void) { return &wl_callback_interface; }
const struct wl_interface *darth_iface_layer_shell(void) { return &zwlr_layer_shell_v1_interface; }
const struct wl_interface *darth_iface_layer_surface(void) { return &zwlr_layer_surface_v1_interface; }

struct wl_proxy *darth_display_get_registry(struct wl_display *d) {
    return (struct wl_proxy *)wl_display_get_registry(d);
}
struct wl_proxy *darth_registry_bind(struct wl_registry *r, uint32_t name, const struct wl_interface *iface, uint32_t version) {
    return (struct wl_proxy *)wl_registry_bind(r, name, iface, version);
}
struct wl_surface *darth_compositor_create_surface(struct wl_compositor *c) {
    return wl_compositor_create_surface(c);
}
struct wl_shm_pool *darth_shm_create_pool(struct wl_shm *shm, int32_t fd, int32_t size) {
    return wl_shm_create_pool(shm, fd, size);
}
struct wl_buffer *darth_shm_pool_create_buffer(struct wl_shm_pool *pool, int32_t offset, int32_t width, int32_t height, int32_t stride, uint32_t format) {
    return wl_shm_pool_create_buffer(pool, offset, width, height, stride, format);
}
void darth_surface_attach(struct wl_surface *s, struct wl_buffer *b, int32_t x, int32_t y) {
    wl_surface_attach(s, b, x, y);
}
void darth_surface_damage(struct wl_surface *s, int32_t x, int32_t y, int32_t w, int32_t h) {
    wl_surface_damage(s, x, y, w, h);
}
void darth_surface_damage_buffer(struct wl_surface *s, int32_t x, int32_t y, int32_t w, int32_t h) {
    wl_surface_damage_buffer(s, x, y, w, h);
}
void darth_surface_destroy(struct wl_surface *s) {
    wl_surface_destroy(s);
}
void darth_surface_commit(struct wl_surface *s) {
    wl_surface_commit(s);
}
struct wl_callback *darth_surface_frame(struct wl_surface *s) {
    return wl_surface_frame(s);
}
struct wl_proxy *darth_layer_shell_get_surface(struct wl_proxy *shell, struct wl_surface *s, struct wl_output *o, uint32_t layer, const char *namespace) {
    return (struct wl_proxy *)zwlr_layer_shell_v1_get_layer_surface((struct zwlr_layer_shell_v1 *)shell, s, o, layer, namespace);
}
void darth_output_release(struct wl_output *output) {
    if (wl_output_get_version(output) >= WL_OUTPUT_RELEASE_SINCE_VERSION) {
        wl_output_release(output);
    } else {
        wl_output_destroy(output);
    }
}
void darth_shm_pool_destroy(struct wl_shm_pool *p) { wl_shm_pool_destroy(p); }
void darth_buffer_destroy(struct wl_buffer *b) { wl_buffer_destroy(b); }
void darth_layer_surface_set_size(struct wl_proxy *ls, uint32_t w, uint32_t h) {
    zwlr_layer_surface_v1_set_size((struct zwlr_layer_surface_v1 *)ls, w, h);
}
void darth_layer_surface_set_anchor(struct wl_proxy *ls, uint32_t anchor) {
    zwlr_layer_surface_v1_set_anchor((struct zwlr_layer_surface_v1 *)ls, anchor);
}
void darth_layer_surface_set_exclusive_zone(struct wl_proxy *ls, int32_t zone) {
    zwlr_layer_surface_v1_set_exclusive_zone((struct zwlr_layer_surface_v1 *)ls, zone);
}
void darth_layer_surface_set_margin(struct wl_proxy *ls, int32_t top, int32_t right, int32_t bottom, int32_t left) {
    zwlr_layer_surface_v1_set_margin((struct zwlr_layer_surface_v1 *)ls, top, right, bottom, left);
}
void darth_layer_surface_set_keyboard_interactivity(struct wl_proxy *ls, uint32_t kb) {
    zwlr_layer_surface_v1_set_keyboard_interactivity((struct zwlr_layer_surface_v1 *)ls, kb);
}
void darth_layer_surface_ack_configure(struct wl_proxy *ls, uint32_t serial) {
    zwlr_layer_surface_v1_ack_configure((struct zwlr_layer_surface_v1 *)ls, serial);
}
void darth_layer_surface_destroy(struct wl_proxy *ls) {
    zwlr_layer_surface_v1_destroy((struct zwlr_layer_surface_v1 *)ls);
}

struct seat {
    struct wl_seat *seat;
    struct wl_pointer *pointer;
    struct wl_surface *surface;
    int x;
    void *context;
    void (*click)(void *, struct wl_surface *, int);
};

static void enter(void *data, struct wl_pointer *pointer, uint32_t serial,
                  struct wl_surface *surface, wl_fixed_t x, wl_fixed_t y) {
    struct seat *seat = data;
    seat->surface = surface;
    seat->x = wl_fixed_to_int(x);
}

static void leave(void *data, struct wl_pointer *pointer, uint32_t serial, struct wl_surface *surface) {
    ((struct seat *)data)->surface = NULL;
}

static void motion(void *data, struct wl_pointer *pointer, uint32_t time, wl_fixed_t x, wl_fixed_t y) {
    ((struct seat *)data)->x = wl_fixed_to_int(x);
}

static void button(void *data, struct wl_pointer *pointer, uint32_t serial, uint32_t time,
                   uint32_t button, uint32_t state) {
    struct seat *seat = data;
    if (button == BTN_LEFT && state == WL_POINTER_BUTTON_STATE_PRESSED && seat->surface && seat->click)
        seat->click(seat->context, seat->surface, seat->x);
}

static void axis(void *data, struct wl_pointer *pointer, uint32_t time, uint32_t axis, wl_fixed_t value) {}
static void frame(void *data, struct wl_pointer *pointer) {}
static void source(void *data, struct wl_pointer *pointer, uint32_t source) {}
static void stop(void *data, struct wl_pointer *pointer, uint32_t time, uint32_t axis) {}
static void discrete(void *data, struct wl_pointer *pointer, uint32_t axis, int32_t discrete) {}

static const struct wl_pointer_listener pointer_listener = {
    .enter = enter, .leave = leave, .motion = motion, .button = button, .axis = axis,
    .frame = frame, .axis_source = source, .axis_stop = stop, .axis_discrete = discrete,
};

static void drop_pointer(struct seat *seat) {
    if (!seat->pointer) return;
    if (wl_pointer_get_version(seat->pointer) >= WL_POINTER_RELEASE_SINCE_VERSION)
        wl_pointer_release(seat->pointer);
    else wl_pointer_destroy(seat->pointer);
    seat->pointer = NULL;
    seat->surface = NULL;
}

static void capabilities(void *data, struct wl_seat *proxy, uint32_t flags) {
    struct seat *seat = data;
    if (!(flags & WL_SEAT_CAPABILITY_POINTER)) {
        drop_pointer(seat);
    } else if (!seat->pointer) {
        seat->pointer = wl_seat_get_pointer(proxy);
        if (seat->pointer) wl_pointer_add_listener(seat->pointer, &pointer_listener, seat);
    }
}

static void seat_name(void *data, struct wl_seat *seat, const char *name) {}

static const struct wl_seat_listener seat_listener = { .capabilities = capabilities, .name = seat_name };

struct seat *darth_seat_bind(struct wl_registry *registry, uint32_t name, uint32_t version) {
    struct seat *seat = calloc(1, sizeof(*seat));
    if (!seat) return NULL;
    seat->seat = wl_registry_bind(registry, name, &wl_seat_interface, version);
    if (!seat->seat) {
        free(seat);
        return NULL;
    }
    wl_seat_add_listener(seat->seat, &seat_listener, seat);
    return seat;
}

void darth_seat_destroy(struct seat *seat) {
    drop_pointer(seat);
    wl_seat_destroy(seat->seat);
    free(seat);
}

void darth_seat_click(struct seat *seat, void *context, void (*click)(void *, struct wl_surface *, int)) {
    seat->context = context;
    seat->click = click;
}

void darth_set_input_region(struct wl_compositor *compositor, struct wl_surface *surface, int x, int width, int height) {
    struct wl_region *region = wl_compositor_create_region(compositor);
    if (!region) return;
    if (width > 0) wl_region_add(region, x, 0, width, height);
    wl_surface_set_input_region(surface, region);
    wl_region_destroy(region);
}
