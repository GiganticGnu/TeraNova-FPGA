#include "xil_types.h"
typedef void (*Xil_ExceptionHandler)(void *data);
typedef void (*Xil_InterruptHandler)(void *data);
#define XIL_EXCEPTION_ID_INT 5U
void Xil_ExceptionInit(void);
void Xil_ExceptionRegisterHandler(u32 id, Xil_ExceptionHandler h, void *data);
void Xil_ExceptionEnable(void);
