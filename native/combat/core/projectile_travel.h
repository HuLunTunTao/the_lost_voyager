#pragma once
#include <cstdint>

namespace combat {
// 每段最多 24 像素；静止也做一次重叠检测，0 表示输入非法或溢出。
int32_t travel_steps(double distance);
} // namespace combat
