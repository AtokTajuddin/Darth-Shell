#include <wayland-client.h>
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
