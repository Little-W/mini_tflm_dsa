#include <stddef.h>
#include <stdint.h>

void *memset(void *p, int value, size_t n)
{
    unsigned char *d = p;
    while (n--) *d++ = (unsigned char)value;
    return p;
}
void *memcpy(void *dst, const void *src, size_t n)
{
    unsigned char *d = dst;
    const unsigned char *s = src;
    while (n--) *d++ = *s++;
    return dst;
}
static uint64_t divide(uint64_t n, uint64_t d, uint64_t *remainder)
{
    uint64_t q = 0, r = 0;
    for (int i = 63; i >= 0; --i) {
        uint64_t high = r >> 63;
        r = (r << 1) | ((n >> i) & 1);
        if (high || r >= d) { r -= d; q |= (uint64_t)1 << i; }
    }
    *remainder = r;
    return q;
}
uint64_t __udivdi3(uint64_t n, uint64_t d) { uint64_t r; return divide(n,d,&r); }
uint64_t __umoddi3(uint64_t n, uint64_t d) { uint64_t r; divide(n,d,&r); return r; }
