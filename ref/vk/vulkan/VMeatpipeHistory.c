#include "VMeatpipeHistory.h"
#include "VBarrier.h"
#include "VCombuf.h"
#include "vk_logs.h"

#define LOG_MODULE meat

void R_VkMeatpipePrepareHistory(const char *name, r_vk_image_t *history, r_vk_image_t *current,
	struct vk_combuf_s *combuf, qboolean discontinuity) {
	if (current) {
		const r_vk_image_t previous = *history;
		*history = *current;
		*current = previous;
	}

	const qboolean uninitialized = current ? history->sync.write.stage == 0
		: history->sync.layout == VK_IMAGE_LAYOUT_UNDEFINED;
	if (discontinuity || uninitialized) {
		WARN("discontinuity: %s", name);
		// A single history can be read by a shader before it is read by a
		// copy. Keep both reads in GENERAL so each is synchronized with the clear.
		R_VkImageClearInLayout(history, combuf, NULL,
			current ? VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL : VK_IMAGE_LAYOUT_GENERAL);
	}
}

void R_VkMeatpipeCopyHistory(r_vk_image_t *source, r_vk_image_t *snapshot,
	struct vk_combuf_s *combuf) {
	ASSERT(source->image != snapshot->image);
	ASSERT(source->format == snapshot->format);
	ASSERT(source->width == snapshot->width && source->height == snapshot->height);

	Barrier barrier = barrierMake(VK_PIPELINE_STAGE_2_COPY_BIT);
	barrierAddImage(&barrier, (r_vkcombuf_barrier_image_t) {
		.image = source,
		.layout = VK_IMAGE_LAYOUT_GENERAL,
		.access = VK_ACCESS_2_TRANSFER_READ_BIT,
	});
	barrierAddImage(&barrier, (r_vkcombuf_barrier_image_t) {
		.image = snapshot,
		.layout = VK_IMAGE_LAYOUT_GENERAL,
		.access = VK_ACCESS_2_TRANSFER_WRITE_BIT,
	});
	barrierCommit(&barrier, combuf);

	const VkImageSubresourceLayers layer = {
		.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT,
		.layerCount = 1,
	};
	const VkImageCopy region = {
		.srcSubresource = layer,
		.dstSubresource = layer,
		.extent = {source->width, source->height, 1},
	};
	vkCmdCopyImage(combuf->cmdbuf, source->image, VK_IMAGE_LAYOUT_GENERAL,
		snapshot->image, VK_IMAGE_LAYOUT_GENERAL, 1, &region);
}
