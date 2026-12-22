#!/usr/bin/env python3

import json
import argparse
import struct
import copy
from spirv import spv
from meatpipe_images import FULL_FRAME, ImageConfig, ImagePlan
import os

# import sys
# print(sys.argv, file=sys.stderr)

parser = argparse.ArgumentParser(description='Build pipeline descriptor')
parser.add_argument('--path', '-p', help='Directory where to look for .spv shader files')
parser.add_argument('--output', '-o', type=argparse.FileType('wb'), help='Compiled pipeline')
parser.add_argument('--depend', '-d', type=argparse.FileType('w'), help='Generate dependency file (.json)')
parser.add_argument('--dot', '-g', type=argparse.FileType('w'), help='Generate graphviz dependency tree (.dot)')
parser.add_argument('--variant', help='Pipeline variant to compile')
parser.add_argument('--image-stats', action='store_true', help='Print logical and physical storage image counts')
parser.add_argument('pipelines', type=argparse.FileType('r'))
# TODO strip debug OpName OpLine etc
args = parser.parse_args()

spvOp = spv['Op']
spvOpNames = dict()
for name, n in spvOp.items():
	spvOpNames[n] = name

#print("cwd", os.path.abspath('.'), file=sys.stderr)

src_dir = os.path.abspath(os.path.dirname(args.pipelines.name))
#print("src", src_dir, file=sys.stderr)

# #dst_dir = os.path.abspath(os.path.dirname(args.output.name))
# #print("dst", dst_dir, file=sys.stderr)

shaders_path = os.path.abspath(args.path if args.path else '.')
#print("shaders_path", shaders_path, file=sys.stderr)

def removeprefix(s, pre):
	return s[len(pre):] if s.startswith(pre) else s

# remove comment lines and fix comma
def prepareJSON(path):
	raw_json = buffer = result = ""
	onecomment = blockcomment = 0
	for char in path.read():
		if (len(buffer) > 1):
			buffer = buffer[1:]
		buffer += char
		if buffer == "*/":
			blockcomment = 0
			raw_json = raw_json[:-1]
		elif blockcomment:
			continue
		elif buffer == "/*":
			blockcomment = 1
		elif char == "\n" or char == "\r":
			buffer = ""
			onecomment = 0
		elif char == "\t" or char == " " or onecomment:
			continue
		elif buffer == "//":
			raw_json = raw_json[:-1]
			onecomment = 1
		elif buffer != "":
			raw_json += char
	raw_json = raw_json.replace(",]","]")
	raw_json = raw_json.replace(",}","}")
	try:
		result = json.loads(raw_json)
		#print(json.dumps(result, sort_keys=False, indent=4))
	except json.decoder.JSONDecodeError as exp:
		print("Decoding JSON has failed")
		print(raw_json)
		raise
	return result

class Serializer:
	def __init__(self, file):
		self.file = file

	def write(self, v):
		self.file.write(v)

	def writeU32(self, v):
		self.write(struct.pack('I', v))

	def writeBytes(self, v):
		self.writeU32(len(v))
		self.write(v)

	def writeString(self, v):
		bs = v.encode('utf-8') + b'\x00'
		rem = len(bs) % 4
		if rem != 0:
			bs += b'\x00' * (4 - rem)
		self.writeBytes(bs)

	def writeArray(self, v):
		self.writeU32(len(v))
		for i in v:
			if isinstance(i, int):
				self.writeU32(i)
			else:
				i.serialize(self)

class ImageFormat:
    VK_FORMAT_UNDEFINED = 0
    VK_FORMAT_R8G8B8A8_UNORM = 37
    VK_FORMAT_R16G16B16A16_SFLOAT = 97
    VK_FORMAT_R32_SFLOAT = 100
    VK_FORMAT_R32G32B32A32_UINT = 107
    VK_FORMAT_R32G32B32A32_SFLOAT = 109

    __map = {
        'Unknown': VK_FORMAT_UNDEFINED,
        'Rgba32f' : VK_FORMAT_R32G32B32A32_SFLOAT,
        'Rgba32ui' : VK_FORMAT_R32G32B32A32_UINT,
        'Rgba16f' : VK_FORMAT_R16G16B16A16_SFLOAT,
        'R32f' : VK_FORMAT_R32_SFLOAT,
        'Rgba8' : VK_FORMAT_R8G8B8A8_UNORM,
        # TODO map more
    }

    __revmap = None

    def mapToVk(fmt):
        if not ImageFormat.__revmap:
            revmap = {}
            formats = spv['ImageFormat']
            for k, v in formats.items():
                if k in ImageFormat.__map:
                    revmap[v] = ImageFormat.__map[k]
            ImageFormat.__revmap = revmap

        return ImageFormat.__revmap[fmt]

class TypeInfo:
	TYPE_SAMPLER = 0
	TYPE_COMBINED_IMAGE_SAMPLER = 1
	TYPE_SAMPLED_IMAGE = 2
	TYPE_STORAGE_IMAGE = 3
	TYPE_UNIFORM_TEXEL_BUFFER = 4
	TYPE_STORAGE_TEXEL_BUFFER = 5
	TYPE_UNIFORM_BUFFER = 6
	TYPE_STORAGE_BUFFER = 7
	TYPE_UNIFORM_BUFFER_DYNAMIC = 8
	TYPE_STORAGE_BUFFER_DYNAMIC = 9
	TYPE_INPUT_ATTACHMENT = 10
	TYPE_INLINE_UNIFORM_BLOCK = 1000138000
	TYPE_ACCELERATION_STRUCTURE_KHR = 1000150000
	TYPE_MUTABLE_VALVE = 1000351000
	TYPE_SAMPLE_WEIGHT_IMAGE_QCOM = 1000440000
	TYPE_BLOCK_MATCH_IMAGE_QCOM = 1000440001

	def __init__(self, type=None, parent=None, count=1):
		self.type = parent.type if parent else type
		self.is_image = parent.is_image if parent else False
		self.image_format = parent.image_format if parent else None
		self.count = count

		# TODO self.writable = None
		# TODO self.readable = None

	def __eq__(self, other):
		if self.type != other.type:
			return False

		if self.count != other.count:
			return False

		assert(self.is_image == other.is_image)

		if self.is_image:
			assert(self.image_format != None)
			assert(other.image_format != None)

			if self.image_format != other.image_format and self.image_format != 0 and other.image_format != 0:
				return False

		return True

	def __repr__(self):
		return 'Type(type=%x is_image=%d image_format=%x count=%d)' % (self.type, self.is_image, self.image_format, self.count)

	def serialize(self, out):
		out.writeU32(self.type)
		out.writeU32(self.count)
		if self.is_image:
			out.writeU32(ImageFormat.mapToVk(self.image_format))

class SpirvNode:
	def __init__(self):
		self.descriptor_set = None
		self.binding = None
		self.non_readable = False
		self.name = None
		self.parent_type_node = None
		self.type = None
		self.storage_class = None
		self.value = None
		self.count = None

	def getType(self):
		node = self
		while node:
			#print(f"Checking node {node.name}, {node.storage_class}, {node.type}")

			if node.type:
				return node.type

			if node.count:
				return TypeInfo(parent=node.parent_type_node.getType(), count = node.count)

			node = node.parent_type_node
		raise Exception('Couldn\'t find type for node %s' % self.name)

	def setStorageClass(self, storage_class):
		if storage_class == spv['StorageClass']['Uniform']:
			# TODO support older spirv shaders
			# E.g. for the same
			# layout (set = 0, binding = 7) readonly buffer SBOLights { LightsMetadata m; } lights;

			# Newer, with --target-env=vulkan-1.2:
			# OpName %lights "lights"
			# OpDecorate %lights DescriptorSet 0
			# OpDecorate %lights Binding 7
			# %lights = OpVariable %_ptr_StorageBuffer_SBOLights StorageBuffer
			#
			# %_ptr_StorageBuffer_SBOLights = OpTypePointer StorageBuffer %SBOLights
			#
			# OpName %SBOLights "SBOLights"
			# OpMemberName %SBOLights 0 "m"
			# OpMemberDecorate %SBOLights 0 NonWritable
			# OpMemberDecorate %SBOLights 0 Offset 0
			# OpDecorate %SBOLights Block

			# Older:
			# OpName %lights "lights"
			# OpDecorate %lights DescriptorSet 0
			# OpDecorate %lights Binding 7
			# %lights = OpVariable %_ptr_Uniform_SBOLights Uniform
			#
			# %_ptr_Uniform_SBOLights = OpTypePointer Uniform %SBOLights
			#
			# OpName %SBOLights "SBOLights"
			# OpMemberName %SBOLights 0 "m"
			# OpMemberDecorate %SBOLights 0 NonWritable
			# OpMemberDecorate %SBOLights 0 Offset 0
			# OpDecorate %SBOLights BufferBlock
			# %SBOLights = OpTypeStruct %LightsMetadata

			self.type = TypeInfo(TypeInfo.TYPE_UNIFORM_BUFFER)
		elif storage_class == spv['StorageClass']['StorageBuffer']:
			self.type = TypeInfo(TypeInfo.TYPE_STORAGE_BUFFER)
		self.storage_class = storage_class
		#print(f"Set node {self.name} storage class {storage_class}, type {self.type}")

class SpirvContext:
	def __init__(self, nodes_count):
		self.nodes = [SpirvNode() for i in range(0, nodes_count)]
		#self.bindings = dict()
		pass

	def getNode(self, index):
		return self.nodes[index]

def spvOpName(ctx, args):
	index = args[0]
	name = struct.pack(str(len(args)-1)+'I', *args[1:]).split(b'\x00')[0].decode('utf8')
	ctx.getNode(index).name = name
	#print('Name for', args[0], name, len(name))

def spvOpDecorate(ctx, args):
	node = ctx.getNode(args[0])
	decor = args[1]
	if decor == spv['Decoration']['DescriptorSet']:
		node.descriptor_set = args[2]
	elif decor == spv['Decoration']['Binding']:
		node.binding = args[2]
	elif decor == spv['Decoration']['NonReadable']:
		node.non_readable = True
	#else:
		#print('Decor ', id, decor)

def spvOpVariable(ctx, args):
	parent_type_node = ctx.getNode(args[0])
	node = ctx.getNode(args[1])
	storage_class = args[2]

	node.parent_type_node = parent_type_node
	node.setStorageClass(storage_class)
	#node.op_type = 'OpVariable'
	#print(node.name, "=(var)>", parent_type_node.name, args[0])

def spvOpTypePointer(ctx, args):
	node = ctx.getNode(args[0])
	storage_class = args[1]
	parent_type_node = ctx.getNode(args[2])

	node.parent_type_node = parent_type_node
	node.setStorageClass(storage_class)
	#node.op_type = 'OpTypePointer'
	#print(node.name, "=(ptr)>", parent_type_node.name, args[2])

def spvOpTypeAccelerationStructureKHR(ctx, args):
	node = ctx.getNode(args[0])
	node.type = TypeInfo(TypeInfo.TYPE_ACCELERATION_STRUCTURE_KHR)

def spvOpTypeImage(ctx, args):
	node = ctx.getNode(args[0])
	sampled_type = args[1]
	dim = args[2]
	depth = args[3]
	arrayed = args[4]
	ms = args[5]
	sampled = args[6]
	image_format = args[7]

	type = TypeInfo.TYPE_STORAGE_IMAGE if sampled == 0 or sampled == 2 else TypeInfo.TYPE_COMBINED_IMAGE_SAMPLER # FIXME ?

	node.type = TypeInfo(type)
	node.type.is_image = True
	node.type.image_format = image_format

	qualifier = None if len(args) < 9 else args[8]

	#print(f"{args[0]}: Image(type={sampled_type}, dim={dim}, depth={depth}, arrayed={arrayed}, ms={ms}, sampled={sampled}, image_format={image_format}, qualifier={qualifier})")

def spvOpTypeSampledImage(ctx, args):
	node = ctx.getNode(args[0])
	image_type = ctx.getNode(args[1])
	node.parent_type_node = image_type

	node.type = TypeInfo(TypeInfo.TYPE_COMBINED_IMAGE_SAMPLER)
	node.type.is_image = True
	node.type.image_format = spv['ImageFormat']['Unknown']

def spvOpTypeArray(ctx, args):
	node = ctx.getNode(args[0])
	element_type = ctx.getNode(args[1])
	length_node = args[2]

	node.count = ctx.getNode(length_node).value
	node.parent_type_node = element_type

	#print(f"{args[0]}: Array(type={args[1]}, length={node.count})")

def spvOpSpecConstant(ctx, args):
	type_node = ctx.getNode(args[0])
	node = ctx.getNode(args[1])
	value = args[2]

	# TODO mind the type
	node.value = value

spvOpHandlers = {
	spvOp['OpName']: spvOpName,
	spvOp['OpDecorate']: spvOpDecorate,
	spvOp['OpVariable']: spvOpVariable,
	spvOp['OpTypePointer']: spvOpTypePointer,
	spvOp['OpTypeAccelerationStructureKHR']: spvOpTypeAccelerationStructureKHR,
	spvOp['OpTypeImage']: spvOpTypeImage,
	spvOp['OpTypeSampledImage']: spvOpTypeSampledImage,
	spvOp['OpTypeArray']: spvOpTypeArray,
	spvOp['OpSpecConstant']: spvOpSpecConstant,
}

def parseSpirv(raw_data):
	if len(raw_data) % 4 != 0:
		raise Exception('SPIR-V size should be divisible by 4')

	size = len(raw_data) // 4
	if size < 5:
		raise Exception('SPIR-V data is too short')

	data = struct.unpack(str(size) + 'I', raw_data)

	if data[0] != spv['MagicNumber']:
		raise Exception('Unexpected magic ' + str(data[0]))

	nodes_count = data[3]
	ctx = SpirvContext(nodes_count)

	off = 5
	while off < size:
		op = data[off] & 0xffff
		words = data[off] >> 16
		args = data[off+1:off+words]
		if op in spvOpHandlers:
			spvOpHandlers[op](ctx, args)
		#print(spvOpNames[op], args)
		off += words

	return ctx

class NameIndex:
	def __init__(self):
		self.__name_to_index = {}
		self.__all = []

	def getIndex(self, name):
		return self.__name_to_index[name] if name in self.__name_to_index else -1

	def getByName(self, name):
		return self.__all[self.__name_to_index[name]] if name in self.__name_to_index else None

	def getByIndex(self, index):
		return self.__all[index]

	def put(self, name, value):
		if name in self.__name_to_index:
			raise Exception('Already have a value for "%s"' % (name))

		index = len(self.__all)
		self.__all.append(value)
		self.__name_to_index[name] = index
		return index

	def __iter__(self):
		return iter(self.__all)

	def serialize(self, out):
		out.writeArray(self.__all)


class Resources:
	def __init__(self):
		self.__storage = NameIndex()

	def getIndex(self, name, node, dependency = None):
		index = self.__storage.getIndex(name)

		if index >= 0:
			res = self.__storage.getByIndex(index)
			if node is not None:
				res.checkSameTypeNode(node)
			return index

		return self.__storage.put(name, self.Resource(name, node, dependency))

	def getByIndex(self, index):
		return self.__storage.getByIndex(index)

	def getByName(self, name):
		index = self.__storage.getIndex(name)
		return self.__storage.getByIndex(index)

	def planImages(self, pipelines, config):
		return ImagePlan(list(self.__storage), pipelines, config, TypeInfo.TYPE_STORAGE_IMAGE)

	class Resource:
		def __init__(self, name, node, dependency = None):
			self.name = name
			self.type = node.getType() if node else None
			self.dependency = dependency
			self.producer = None

		def checkSameTypeNode(self, node):
			if not self.type:
				self.type = node.getType()
				return

			if self.type != node.getType():
				raise Exception('Conflicting types for resource "%s": %s != %s' % (self.name, self.type, type))

resources = Resources()

class Binding:
	STAGE_VERTEX_BIT = 0x00000001
	STAGE_TESSELLATION_CONTROL_BIT = 0x00000002
	STAGE_TESSELLATION_EVALUATION_BIT = 0x00000004
	STAGE_GEOMETRY_BIT = 0x00000008
	STAGE_FRAGMENT_BIT = 0x00000010
	STAGE_COMPUTE_BIT = 0x00000020
	STAGE_ALL_GRAPHICS = 0x0000001F
	STAGE_ALL = 0x7FFFFFFF
	STAGE_RAYGEN_BIT_KHR = 0x00000100
	STAGE_ANY_HIT_BIT_KHR = 0x00000200
	STAGE_CLOSEST_HIT_BIT_KHR = 0x00000400
	STAGE_MISS_BIT_KHR = 0x00000800
	STAGE_INTERSECTION_BIT_KHR = 0x00001000
	STAGE_CALLABLE_BIT_KHR = 0x00002000
	STAGE_TASK_BIT_NV = 0x00000040
	STAGE_MESH_BIT_NV = 0x00000080
	STAGE_SUBPASS_SHADING_BIT_HUAWEI = 0x00004000

	# TODO same values for meatpipe.c too
	WRITE_BIT = 0x80000000
	CREATE_BIT = 0x40000000
	READ_WRITE_BIT = 0x20000000

	def __init__(self, node):
		self.write = node.name.startswith('out_')
		self.read_write = self.write and not node.non_readable and node.getType().type == TypeInfo.TYPE_STORAGE_IMAGE
		self.create = self.write
		self.index = node.binding
		self.descriptor_set = node.descriptor_set
		self.stages = 0

		prev_name = removeprefix(node.name, 'prev_') if node.name.startswith('prev_') else None
		prev_resource_index = resources.getIndex(prev_name, None) if prev_name else None

		resource_name = removeprefix(node.name, 'out_') if self.write else node.name
		if not self.write and prev_name is None:
			resource_name = input_aliases.get(resource_name, resource_name)
		self.__resource_index = resources.getIndex(resource_name, node, prev_resource_index)

		if prev_resource_index is not None:
			self.create = True

		assert(self.descriptor_set >= 0)
		assert(self.descriptor_set < 255)

		assert(self.index >= 0)
		assert(self.index < 255)

	# For sorting READ-ONLY first, and WRITE later
	def __lt__(self, right):
		if self.write < right.write:
			return True
		elif self.write > right.write:
			return False

		if self.descriptor_set < right.descriptor_set:
			return True
		elif self.descriptor_set > right.descriptor_set:
			return False

		if self.index < right.index:
			return True
		elif self.index > right.index:
			return False

		return self.__resource_index < right.__resource_index

	def __str__(self):
		return f"Binding(resource_index={self.__resource_index}, ds={self.descriptor_set}, b={self.index}, write={self.write}, stages={self.stages})"

	def __repr__(self):
		return self.__str__()

	def getResource(self):
		return resources.getByIndex(self.__resource_index)

	def serialize(self, out, plan, pass_index):
		header = (self.descriptor_set << 8) | self.index
		if self.write:
			header |= Binding.WRITE_BIT
		if self.create:
			header |= Binding.CREATE_BIT
		if self.read_write:
			header |= Binding.READ_WRITE_BIT
		out.writeU32(header)
		out.writeU32(plan.binding_index(self.__resource_index, pass_index))
		out.writeU32(self.stages)

class Shader:
	def __init__(self, name, fullpath):
		self.name = name
		self.__fullpath = fullpath
		self.__raw_data = None
		self.__bindings = None
		#print(name, '=>', len(self.raw_data))

	def __str__(self):
		return self.name
		# ret = ''
		# for index, node in enumerate(self.__spirv.nodes):
		# 	if node.descriptor_set is not None:
		# 		ret += ('[%d:%d] (id=%d) %s\n' % (node.descriptor_set, node.binding, index, node.name))
		# return ret

	def getRawData(self):
		if not self.__raw_data:
			self.__raw_data = open(self.__fullpath, 'rb').read()

		return self.__raw_data

	def getBindings(self):
		if self.__bindings:
			return self.__bindings

		#print("Parsing", self.name)
		spirv = parseSpirv(self.getRawData())

		bindings = []
		for node in spirv.nodes:
			if node.binding == None or node.descriptor_set == None:
				continue
			bindings.append(Binding(node))

		self.__bindings = bindings
		return self.__bindings

	def getFilePath(self):
		return self.__fullpath

class Shaders:
	__suffixes = {
		Binding.STAGE_COMPUTE_BIT: '.comp.spv',
		Binding.STAGE_RAYGEN_BIT_KHR: '.rgen.spv',
		Binding.STAGE_ANY_HIT_BIT_KHR: '.rahit.spv',
		Binding.STAGE_CLOSEST_HIT_BIT_KHR: '.rchit.spv',
		Binding.STAGE_MISS_BIT_KHR: '.rmiss.spv'
	}

	def __init__(self):
		self.__map = dict()
		self.__shaders = []

	def load(self, name, stage):
		name = name + self.__suffixes[stage]
		fullpath = os.path.join(shaders_path, name)
		if name in self.__map:
			return self.__shaders[self.__map[name]]

		shader = Shader(name, fullpath)

		index = len(self.__shaders)
		self.__shaders.append(shader)
		self.__map[name] = index

		return shader

	def parse(self):
		for s in self.__shaders:
			s.getBindings()

	def getIndex(self, shader):
		return self.__map[shader.name]

	def serialize(self, out):
		out.writeU32(len(self.__shaders))
		for shader in self.__shaders:
			out.writeString(shader.name)
			out.writeBytes(shader.getRawData())

	def getAllFiles(self):
		return [shader.getFilePath() for shader in self.__shaders]

shaders = Shaders()

PIPELINE_COMPUTE = 1
PIPELINE_RAYTRACING = 2
NO_SHADER = 0xffffffff

class Pipeline:
	def __init__(self, name, type_id):
		self.name = name
		self.type = type_id
		self.extent = FULL_FRAME
		self.__shaders = []
		self.__sorted_bindings = None

	def addShader(self, shader_name, stage):
		shader = shaders.load(shader_name, stage)
		self.__shaders.append((shader, stage))
		return shader

	def __mergeBindings(self):
		bindings = {}
		for shader, stage in self.__shaders:
			for binding in shader.getBindings():
				addr = (binding.descriptor_set, binding.index)
				if not addr in bindings:
					bindings[addr] = copy.deepcopy(binding)

				bindings[addr].stages |= stage
				bindings[addr].read_write |= binding.read_write
		return bindings

	def bindings(self):
		if not self.__sorted_bindings:
			self.__sorted_bindings = sorted(self.__mergeBindings().values())

		return self.__sorted_bindings

	def serialize(self, out, plan, pass_index):
		out.writeU32(self.type)
		out.writeString(self.name)
		self.extent.serialize(out)
		plan.serialize_copies(out, pass_index)
		bindings = self.bindings()
		out.writeU32(len(bindings))
		for binding in bindings:
			binding.serialize(out, plan, pass_index)

class PipelineRayTracing(Pipeline):
	__hit2stage = {
		'closest': Binding.STAGE_CLOSEST_HIT_BIT_KHR,
		'any': Binding.STAGE_ANY_HIT_BIT_KHR,
	}
	def __init__(self, name, desc):
		super().__init__(name, PIPELINE_RAYTRACING)
		self.rgen = self.addShader(desc['rgen'], Binding.STAGE_RAYGEN_BIT_KHR)
		self.miss = [] if not 'miss' in desc else [self.addShader(s, Binding.STAGE_MISS_BIT_KHR) for s in desc['miss']]
		self.hit = [] if not 'hit' in desc else [self.__loadHit(hit) for hit in desc['hit']]

	def serialize(self, out, plan, pass_index):
		super().serialize(out, plan, pass_index)
		out.writeU32(shaders.getIndex(self.rgen))
		out.writeArray([shaders.getIndex(s) for s in self.miss])

		out.writeU32(len(self.hit))
		for hit in self.hit:
			out.writeU32(shaders.getIndex(hit['closest']) if 'closest' in hit else NO_SHADER)
			out.writeU32(shaders.getIndex(hit['any']) if 'any' in hit else NO_SHADER)

	def __loadHit(self, hit):
		ret = dict()
		for k, v in hit.items():
			ret[k] = self.addShader(v, self.__hit2stage[k])
		return ret

class PipelineCompute(Pipeline):
	def __init__(self, name, desc):
		super().__init__(name, PIPELINE_COMPUTE)
		self.comp = self.addShader(desc['comp'], Binding.STAGE_COMPUTE_BIT)

	def serialize(self, out, plan, pass_index):
		super().serialize(out, plan, pass_index)
		out.writeU32(shaders.getIndex(self.comp))

def parsePipeline(pipelines_desc, name, desc):
	if 'inherit' in desc:
		inherit = pipelines_desc[desc['inherit']]
		for k, v in inherit.items():
			if not k in desc:
				desc[k] = v
	if 'rgen' in desc:
		return PipelineRayTracing(name, desc)
	elif 'comp' in desc:
		return PipelineCompute(name, desc)

def fillResourceProducers(pipelines):
	for (index, pipeline) in enumerate(pipelines):
		for binding in pipeline.bindings():
			if not binding.create:
				continue

			resource = binding.getResource()
			if resource.producer:
				raise Exception('Resource "%s" already has producer "%s"' % (resource.name, pipelines.getByIndex(resource.producer).name))

			resource.producer = index

def loadPipelines():
	pipelines = NameIndex()
	pipelines_desc = prepareJSON(args.pipelines)
	config = ImageConfig(pipelines_desc.pop('$images', {}))
	variants = pipelines_desc.pop('$variants', {})
	variant = args.variant or next(iter(variants), None)
	aliases = variants[variant].get('aliases', {}) if variant is not None else {}
	for k, v in pipelines_desc.items():
		bypass = v.get('bypass', [])
		if isinstance(bypass, str):
			bypass = [bypass]
		if v.get('template') or (variant is not None and variant in bypass):
			continue
		pipeline = parsePipeline(pipelines_desc, k, v)
		if 'dispatch' in v:
			pipeline.extent = config.extents[v['dispatch']]
		pipelines.put(k, pipeline)

	# FIXME: currently doesn't work due to denoiser reusing shX_ping/pong resources inbetween passes
	# FIXME: blocked by https://github.com/w23/xash3d-fwgs/issues/774
	#fillResourceProducers(pipelines)

	return pipelines, config, aliases

def writeOutput(file, pipelines, plan):
	out = Serializer(file)
	out.write(b'MEA3')
	plan.serialize(out)
	shaders.serialize(out)
	passes = list(pipelines)
	out.writeU32(len(passes))
	for index, pipeline in enumerate(passes):
		pipeline.serialize(out, plan, index)

pipelines, image_config, input_aliases = loadPipelines()

if args.depend:
	json.dump([os.path.relpath(file) for file in shaders.getAllFiles()], args.depend)

if args.output or args.image_stats:
	shaders.parse()
	plan = resources.planImages(pipelines, image_config)
	if args.output:
		writeOutput(args.output, pipelines, plan)
if args.image_stats:
	print(f'Storage images: {plan.logical_images} logical, {plan.physical_images} physical '
	      f'({plan.logical_images - plan.physical_images} saved by pooling)')

# TODO make an integration test for this
if args.dot:
	dest = resources.getByName('dest')
	# TODO check that it's an image

	# Walk the tree
	visited_res = dict()
	visited_pipe = dict()
	def visitResource(res):
		if res.name in visited_res:
			return
		visited_res[res.name] = True

		producer = pipelines.getByIndex(res.producer) if res.producer else None

		if producer:
			args.dot.write('%s [shape=oval];\n' % res.name)
		else:
			args.dot.write('%s [shape=oval,style=filled,color="#ffff80"];\n' % res.name)
			return

		if producer.name in visited_pipe:
			return
		visited_pipe[producer.name] = True

		pipeline = pipelines.getByIndex(res.producer)
		args.dot.write('%s [shape=box,style=filled,color="#ff9090"];\n' % pipeline.name)

		for binding in pipeline.bindings():
			resource = binding.getResource()

			if binding.create:
				args.dot.write('%s -> %s;\n' % (pipeline.name, resource.name))
			else:
				args.dot.write('%s -> %s;\n' % (resource.name, pipeline.name))
				visitResource(resource)

	#args.dot.write('digraph %s {\n' % args.pipelines.name)
	args.dot.write('digraph rendergraph {\n')
	visitResource(dest)
	args.dot.write('}\n')
