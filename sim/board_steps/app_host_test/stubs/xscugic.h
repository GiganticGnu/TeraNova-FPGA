#include "xil_types.h"
#include "xil_exception.h"
typedef struct { UINTPTR CpuBaseAddress; } XScuGic_Config;
typedef struct { int dummy; } XScuGic;
XScuGic_Config *XScuGic_LookupConfig(UINTPTR id);
int XScuGic_CfgInitialize(XScuGic *p, XScuGic_Config *c, UINTPTR base);
int XScuGic_Connect(XScuGic *p, u32 id, Xil_InterruptHandler h, void *ref);
void XScuGic_SetPriorityTriggerType(XScuGic *p, u32 id, u8 prio, u8 trig);
void XScuGic_Enable(XScuGic *p, u32 id);
void XScuGic_Disable(XScuGic *p, u32 id);
void XScuGic_InterruptHandler(void *p);
