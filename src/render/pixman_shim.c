#include <pixman-1/pixman.h>
#include <stdint.h>

pixman_image_t *darth_px_dst(uint32_t *data, int w, int h) {
    return pixman_image_create_bits(PIXMAN_a8r8g8b8, w, h, data, w * 4);
}
pixman_image_t *darth_px_solid(uint8_t r, uint8_t g, uint8_t b, uint8_t a) {
    /* wl_shm ARGB8888 is premultiplied alpha; premultiply here with the same
     * rounding as rect.premultiply() and pass the result to pixman. */
    uint8_t pr = (uint8_t)(((uint32_t)r * (uint32_t)a + 127) / 255);
    uint8_t pg = (uint8_t)(((uint32_t)g * (uint32_t)a + 127) / 255);
    uint8_t pb = (uint8_t)(((uint32_t)b * (uint32_t)a + 127) / 255);
    pixman_color_t col = { .red = (uint16_t)(pr * 257), .green = (uint16_t)(pg * 257), .blue = (uint16_t)(pb * 257), .alpha = (uint16_t)(a * 257) };
    return pixman_image_create_solid_fill(&col);
}
pixman_image_t *darth_px_mask(const uint8_t *m, int w, int h, int stride) {
    return pixman_image_create_bits(PIXMAN_a8, w, h, (uint32_t *)m, stride);
}
/* Composite a solid source through an a8 mask. The mask is full-buffer sized,
 * so mask_x/mask_y address the same buffer pixel coordinates as dst_x/dst_y. */
void darth_px_over(pixman_image_t *src, pixman_image_t *mask, pixman_image_t *dst,
                   int mask_x, int mask_y, int dst_x, int dst_y, int w, int h) {
    pixman_image_composite32(PIXMAN_OP_OVER, src, mask, dst, 0, 0, mask_x, mask_y, dst_x, dst_y, w, h);
}
void darth_px_unref(pixman_image_t *img) {
    pixman_image_unref(img);
}
