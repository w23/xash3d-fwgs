"""Compile logical storage images into physical images for an ordered meatpipe."""

from collections import defaultdict
from dataclasses import dataclass


@dataclass(frozen=True)
class Extent:
    # Each axis is either fixed (divisor 0) or ceil(frame / divisor) * tiles.
    divisors: tuple = (1, 1)
    sizes: tuple = (1, 1)

    @classmethod
    def from_config(cls, config):
        fixed = 'fixed' in config
        extent = cls((0, 0) if fixed else tuple(config['divisor']),
                     tuple(config['fixed'] if fixed else config.get('tiles', (1, 1))))
        for pair in (extent.sizes,) if fixed else (extent.divisors, extent.sizes):
            if len(pair) != 2 or any(type(value) is not int or not 1 <= value <= 65535 for value in pair):
                raise ValueError(f'Invalid image extent: {config}')
        return extent

    def serialize(self, out):
        for value in (*self.divisors, *self.sizes):
            out.writeU32(value)


FULL_FRAME = Extent()


class ImageConfig:
    def __init__(self, config):
        self.persistent = set(config.get('persistent', ())) | {'dest'}
        self.single_history = set(config.get('single_history', ()))
        self.extents = {}
        self.image_extents = {}
        for group, desc in config.get('extents', {}).items():
            extent = Extent.from_config(desc)
            self.extents[group] = extent
            for name in desc.get('images', ()):
                if name in self.image_extents:
                    raise ValueError(f'Multiple extents for image {name}')
                self.image_extents[name] = extent

    def image_extent(self, resource, source):
        extent = self.image_extents.get(resource.name)
        if source is not None:
            inherited = self.image_extents.get(source.name, FULL_FRAME)
            if extent is not None and extent != inherited:
                raise ValueError(f'History image {resource.name} must match {source.name}')
            return inherited
        return extent or FULL_FRAME


@dataclass
class PhysicalResource:
    name: str
    type: object
    extent: Extent
    dependency: int
    single_history: bool


class ImagePlan:
    def __init__(self, resources, passes, config, storage_image_type):
        self.physical = []
        self.indexes = {}
        self.logical_images = 0
        self.physical_images = 0
        self.copies = defaultdict(list)
        self.history_inputs = {}

        # A pass occupies both ends of a lifetime. Two images bound in the
        # same dispatch must have distinct slots, even on a last read.
        accesses = defaultdict(dict)
        created = set()
        written = set()
        for step, pipeline in enumerate(passes):
            step = 2 * step + 1
            for binding in pipeline.bindings():
                resource = binding.getResource()
                write_only = binding.write and not binding.read_write
                accesses[resource.name][step] = accesses[resource.name].get(step, True) and write_only
                if binding.create:
                    created.add(resource.name)
                if binding.write:
                    written.add(resource.name)

        history = set()
        history_links = {}
        single_history = set()
        for index, resource in enumerate(resources):
            if resource.dependency is None or resource.name not in accesses:
                continue
            source = resources[resource.dependency]
            if (source.name == resource.name or source.name not in created
                    or source.type != resource.type or source.dependency is not None
                    or source.name in history):
                raise ValueError(f'Invalid history link {resource.name} -> {source.name}')
            history.update((resource.name, source.name))

            if source.name not in config.single_history:
                history_links[index] = resource.dependency
                continue

            first_write = min(accesses[source.name])
            if not accesses[source.name][first_write] or resource.name in written:
                raise ValueError(f'Single history {source.name} needs a write-only first use and read-only history')

            config.image_extent(resource, source)
            single_history.add(source.name)
            self.history_inputs[index] = (resource.dependency, first_write)
            history.remove(resource.name)
            late_reads = {step: read for step, read in accesses.pop(resource.name).items()
                          if step >= first_write}
            if late_reads:
                # The copy runs after the preceding shader and before the first
                # shader that overwrites the persistent image.
                late_reads[first_write - 1] = True
                accesses[resource.name] = late_reads
                self.copies[first_write // 2].append((resource.dependency, index))

        # Keep a lifetime continuous through repeated writes. A later write
        # can update just part of an image or be conditional in the shader.
        pools = defaultdict(list)
        by_first_use = sorted((i for i, resource in enumerate(resources) if resource.name in accesses),
                              key=lambda i: min(accesses[resources[i].name]))
        for index in by_first_use:
            resource = resources[index]
            extent = config.image_extent(resource, resources[resource.dependency]
                                         if resource.dependency is not None else None)
            steps = accesses[resource.name]
            first, last = min(steps), max(steps)
            if resource.name not in created:
                self._append(index, resource, extent)
                continue
            if resource.type.type != storage_image_type or resource.type.count != 1 or not resource.type.image_format:
                raise ValueError(f'Expected a formatted storage image for {resource.name}')

            self.logical_images += 1
            if resource.name in history or resource.name in config.persistent or not steps[first]:
                self._append(index, resource, extent, dependency=history_links.get(index),
                             single_history=resource.name in single_history)
                self.physical_images += 1
                continue

            key = (resource.type.image_format, extent)
            pool = pools[key]
            for slot, (end, physical_index) in enumerate(pool):
                if end < first:
                    self.indexes[index] = physical_index
                    pool[slot] = (last, physical_index)
                    break
            else:
                # Stable across variants so a reload can retain compatible images.
                signature = '_'.join(map(str, (key[0], *extent.divisors, *extent.sizes)))
                name = f'$pool_{signature}_{len(pool)}'
                pool.append((last, self._append(index, resource, extent, name)))
                self.physical_images += 1

    def _append(self, logical_index, resource, extent, name=None, dependency=None, single_history=False):
        index = len(self.physical)
        self.indexes[logical_index] = index
        self.physical.append(PhysicalResource(name or resource.name, resource.type, extent,
                                              dependency, single_history))
        return index

    def binding_index(self, index, pass_index):
        source, first_write = self.history_inputs.get(index, (index, 0))
        if 2 * pass_index + 1 < first_write:
            index = source
        return self.indexes[index]

    def serialize_copies(self, out, pass_index):
        copies = self.copies.get(pass_index, ())
        out.writeU32(len(copies))
        for source, target in copies:
            out.writeU32(self.indexes[source])
            out.writeU32(self.indexes[target])

    def serialize(self, out):
        out.writeU32(len(self.physical))
        for resource in self.physical:
            out.writeString(resource.name)
            resource.type.serialize(out)
            if resource.type.is_image:
                dep = resource.dependency
                out.writeU32(self.indexes[dep] + 1 if dep is not None else 0)
                resource.extent.serialize(out)
                out.writeU32(int(resource.single_history))
