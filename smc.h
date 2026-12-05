// Maximum charge level on Intel MacBooks (SMC key BCLM).
#pragma once
int smc_get_limit(void);       // current level, or -1 if this Mac doesn't have the control
int smc_set_limit(int level);  // 0 on success; needs root; only accepts 50...100
