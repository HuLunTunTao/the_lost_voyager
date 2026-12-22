#include "projectile_travel.h"
#include <cmath>

namespace combat {
int32_t travel_steps(double distance) {
	if (!std::isfinite(distance) || distance < 0)
		return 0;
	if (distance <= 24)
		return 1;
	const double count = std::ceil(distance / 24);
	return count > INT32_MAX ? 0 : static_cast<int32_t>(count);
}
} // namespace combat
