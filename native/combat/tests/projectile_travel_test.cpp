#include "core/projectile_travel.h"
#include <cmath>
#include <iostream>

int main(int argc, char **) {
	using combat::travel_steps;
	constexpr double limit = 24.0 * INT32_MAX;
	if (argc > 1 || travel_steps(-1) || travel_steps(NAN) || travel_steps(INFINITY) || travel_steps(0) != 1 ||
		travel_steps(24) != 1 || travel_steps(std::nextafter(24.0, 25.0)) != 2 || travel_steps(48) != 2 ||
		travel_steps(limit) != INT32_MAX || travel_steps(limit + 1)) {
		std::cerr << "projectile_travel_test: FAIL\n";
		return 1;
	}
	std::cout << "projectile_travel_test: OK\n";
}
