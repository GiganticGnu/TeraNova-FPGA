#include "xil_types.h"
typedef struct { UINTPTR BaseAddress; } XGpio;
int XGpio_Initialize(XGpio *p, UINTPTR base);
void XGpio_SetDataDirection(XGpio *p, unsigned ch, u32 dir);
u32 XGpio_DiscreteRead(XGpio *p, unsigned ch);
void XGpio_DiscreteWrite(XGpio *p, unsigned ch, u32 v);
