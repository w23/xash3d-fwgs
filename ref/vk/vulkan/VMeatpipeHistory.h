#pragma once

#include "VImage.h"

void R_VkMeatpipePrepareHistory(const char *name, r_vk_image_t *history, r_vk_image_t *current,
	struct vk_combuf_s *combuf, qboolean discontinuity);
void R_VkMeatpipeCopyHistory(r_vk_image_t *source, r_vk_image_t *snapshot,
	struct vk_combuf_s *combuf);
