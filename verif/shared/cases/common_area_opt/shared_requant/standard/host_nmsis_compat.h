/* 在主机上编译 NMSIS 通用实现所需的内存操作定义。 */
#include <stdint.h>
#include <string.h>
#define __ASM __asm__
#define __RESTRICT __restrict
static inline int32_t __SSAT(int32_t value, unsigned bits) {
    int32_t hi=(int32_t)((1u<<(bits-1))-1u),lo=-hi-1;
    return value>hi?hi:value<lo?lo:value;
}
static inline int32_t __LW(const void* ptr) {int32_t v;memcpy(&v,ptr,4);return v;}
static inline void __SW(void* ptr,int32_t v) {memcpy(ptr,&v,4);}
