#pragma once

#include "volume/volume_quantities.hpp"
#include <optional>

bool pulseMasterVolumeEnabled();
std::optional<AirPlayVolume> pulseMasterVolume();
bool setPulseMasterVolume(AirPlayVolume level);
