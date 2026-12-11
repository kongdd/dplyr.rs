#include <R_ext/Rdynload.h>
#include <R_ext/Visibility.h>

extern void R_init_floodr_extendr(DllInfo *dll);

void attribute_visible R_init_floodr(DllInfo *dll) {
    R_init_floodr_extendr(dll);
}
