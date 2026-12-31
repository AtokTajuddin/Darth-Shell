#include <pixman-1/pixman.h>

pixman_image_t *darth_px_dst(uint32_t *data, int w, int h) {
    return pixman_image_create_bits(PIXMAN_a8r8g8b8, w, h, data, w * 4);
}
pixman_image_t *darth_px_solid(uint8_t r, uint8_t g, uint8_t b, uint8_t a) {
    pixman_color_t col = { .red = (uint16_t)(r * 257), .green = (uint16_t)(g * 257), .blue = (uint16_t)(b * 257), .alpha = (uint16_t)(a * 257) };
    return pixman_image_create_solid_fill(&col);
}
pixman_image_t *darth_px_mask(const uint8_t *m, int w, int h, int stride) {
    return pixman_image_create_bits(PIXMAN_a8, w, h, (uint32_t *)m, stride);
}
void darth_px_over(pixman_image_t *src, pixman_image_t *mask, pixman_image_t *dst, int x, int y, int w, int h) {
    pixman_image_composite32(PIXMAN_OP_OVER, src, mask, dst, 0, 0, 0, 0, x, y, w, h);
}
void darth_px_unref(pixman_image_t *img) {
    pixman_image_unref(img);
}
