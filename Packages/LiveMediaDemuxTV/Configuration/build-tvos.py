"""Build minimal static tvOS FFmpeg demuxer XCFramework for LiveMediaDemuxTV."""
import argparse
import hashlib
import json
import os
import pathlib
import re
import shutil
import subprocess
import tarfile

ROOT = pathlib.Path(__file__).resolve().parents[3]
PACKAGE = ROOT / 'Packages/LiveMediaDemuxTV'
WORK = ROOT / 'build/live-demux-tv'
SOURCES = WORK / 'sources'
DEVELOPER = pathlib.Path('/Applications/Xcode.app/Contents/Developer')
BIN = DEVELOPER / 'Toolchains/XcodeDefault.xctoolchain/usr/bin'
LLVM_BIN = pathlib.Path('/opt/homebrew/opt/llvm/bin')


def run(args, cwd=None, env=None):
	print(' '.join(map(str, args)), flush=True)
	subprocess.run(list(map(str, args)), cwd=cwd, env=env, check=True)


def sdk_info(arch, sdk):
	platform_name = 'AppleTVOS.platform' if sdk == 'appletvos' else 'AppleTVSimulator.platform'
	sdk_name = 'AppleTVOS.sdk' if sdk == 'appletvos' else 'AppleTVSimulator.sdk'
	sysroot = DEVELOPER / 'Platforms' / platform_name / 'Developer/SDKs' / sdk_name
	triple = f'{arch}-apple-tvos18.0' + ('' if sdk == 'appletvos' else '-simulator')
	return sysroot, triple


def extract():
	dest = SOURCES / 'ffmpeg'
	if dest.exists():
		return
	archive = SOURCES / 'ffmpeg.tar.gz'
	if not archive.exists():
		raise FileNotFoundError(f'Missing FFmpeg source archive: {archive}')
	with tarfile.open(archive) as tar:
		members = tar.getmembers()
		if not members:
			raise RuntimeError(f'Empty archive: {archive}')
		top = members[0].name.split('/')[0]
		tar.extractall(SOURCES, filter='data')
	extracted = SOURCES / top
	if extracted != dest:
		extracted.rename(dest)


def build(arch, sdk):
	sysroot, triple = sdk_info(arch, sdk)
	folder = WORK / f'{sdk}-{arch}'
	prefix = folder / 'prefix'
	if prefix.exists():
		shutil.rmtree(prefix)
	prefix.mkdir(parents=True, exist_ok=True)

	ff = folder / 'ffmpeg'
	if ff.exists():
		shutil.rmtree(ff)
	ff.mkdir(parents=True, exist_ok=True)

	flags = f'-target {triple} -isysroot {sysroot} -fvisibility=hidden'
	env = os.environ.copy()
	env.update(
		CC=str(BIN / 'clang'),
		CXX=str(BIN / 'clang++'),
		AR=str(BIN / 'ar'),
		RANLIB=str(BIN / 'ranlib'),
		CFLAGS=flags,
		CXXFLAGS=flags,
	)

	config = [
		SOURCES / 'ffmpeg/configure',
		f'--prefix={prefix}',
		'--target-os=darwin',
		f'--arch={arch}',
		f'--cc={BIN / "clang"}',
		f'--cxx={BIN / "clang++"}',
		f'--ar={BIN / "ar"}',
		f'--ranlib={BIN / "ranlib"}',
		'--enable-cross-compile',
		f'--sysroot={sysroot}',
		f'--extra-cflags={flags}',
		f'--extra-ldflags={flags}',
		'--enable-static',
		'--disable-shared',
		'--disable-gpl',
		'--disable-nonfree',
		'--disable-programs',
		'--disable-doc',
		'--disable-network',
		'--disable-autodetect',
		'--disable-everything',
		'--enable-avcodec',
		'--enable-avformat',
		'--disable-avfilter',
		'--disable-avdevice',
		'--disable-swscale',
		'--disable-swresample',
		'--enable-demuxer=mpegts,live_flv',
		'--enable-parser=h264,aac',
		'--enable-bsf=aac_adtstoasc',
		'--enable-muxer=mp4',
	]
	jobs = str(min(os.cpu_count() or 6, 8))
	run(config, cwd=ff, env=env)
	run(['make', f'-j{jobs}'], cwd=ff, env=env)
	run(['make', 'install'], cwd=ff, env=env)
	return folder, prefix


def namespace_and_package(folder, prefix, arch, sdk):
	nm = LLVM_BIN / 'llvm-nm'
	objcopy = LLVM_BIN / 'llvm-objcopy'
	libs = [prefix / 'lib' / name for name in ('libavformat.a', 'libavcodec.a', 'libavutil.a')]
	for lib in libs:
		if not lib.exists():
			raise FileNotFoundError(f'Expected static library missing: {lib}')

	symbols = set()
	for lib in libs:
		output = subprocess.check_output(
			[nm, '--defined-only', '--extern-only', '--format=posix', str(lib)],
			text=True,
		)
		for line in output.splitlines():
			fields = line.split()
			if len(fields) >= 2 and len(fields[1]) == 1 and fields[1].isalpha():
				symbol = fields[0]
				if (
					symbol.startswith('_')
					and not symbol.startswith('__OBJC')
					and not symbol.startswith('___cxa')
					and not symbol.startswith('___gxx')
				):
					symbols.add(symbol)

	mapping = folder / 'namespace.map'
	mapping.write_text(''.join(f'{symbol} _swiftpili_export{symbol}\n' for symbol in sorted(symbols)))

	headers = folder / 'Headers'
	if headers.exists():
		shutil.rmtree(headers)
	shutil.copytree(prefix / 'include', headers)

	defines = [
		'#ifndef SWIFTPILI_EXPORT_DEPENDENCY_NAMESPACE',
		'#define SWIFTPILI_EXPORT_DEPENDENCY_NAMESPACE',
	]
	for symbol in sorted(symbols):
		identifier = symbol[1:]
		if re.fullmatch(r'[A-Za-z][A-Za-z0-9_]*', identifier):
			defines.append(f'#define {identifier} swiftpili_export_{identifier}')
	defines += [
		'int swiftpili_export_av_log2(unsigned value);',
		'int swiftpili_export_av_log2_16bit(unsigned value);',
		'#endif',
	]
	(headers / 'ExportNamespace.h').write_text('\n'.join(defines) + '\n')
	(headers / 'ExportMediaDependencies.h').write_text('#include "ExportNamespace.h"\n')

	objects = folder / 'namespaced'
	if objects.exists():
		shutil.rmtree(objects)
	objects.mkdir(parents=True, exist_ok=True)
	rewritten = []
	for index, lib in enumerate(libs):
		dest = objects / f'{index}-{lib.name}'
		run([objcopy, f'--redefine-syms={mapping}', lib, dest])
		rewritten.append(dest)

	combined = folder / 'libLiveDemuxDependencies.a'
	if combined.exists():
		combined.unlink()
	run([BIN / 'libtool', '-static', '-o', combined] + rewritten)

	original_names = set(symbols)
	remaining = subprocess.check_output([nm, '--extern-only', '--format=posix', str(combined)], text=True)
	leaked = []
	for line in remaining.splitlines():
		fields = line.split()
		if len(fields) >= 2 and fields[0] in original_names:
			leaked.append(fields[0])
	if leaked:
		raise RuntimeError('Unnamespaced native symbols: ' + ','.join(sorted(set(leaked))[:20]))

	defined_output = subprocess.check_output(
		[nm, '--defined-only', '--extern-only', '--format=posix', str(combined)],
		text=True,
	)
	defined = {
		line.split()[0]
		for line in defined_output.splitlines()
		if len(line.split()) > 1 and len(line.split()[1]) == 1
	}
	undefined_output = subprocess.check_output([nm, '--undefined-only', '--format=posix', str(combined)], text=True)
	unresolved = {
		line.split()[0]
		for line in undefined_output.splitlines()
		if len(line.split()) > 1 and line.split()[1] == 'U'
	} - defined
	missing = [name for name in unresolved if name.startswith('_swiftpili_export')]
	if missing:
		raise RuntimeError('Incomplete demux dependency closure: ' + ','.join(sorted(missing)[:20]))

	sysroot, triple = sdk_info(arch, sdk)
	c_root = PACKAGE / 'Sources/CLiveMediaDemuxTV'
	for source_name in ('LiveMediaDemux.c', 'LiveMediaCodec.c'):
		obj_name = source_name.replace('.c', '.o')
		run([
			BIN / 'clang',
			'-target', triple,
			'-isysroot', sysroot,
			'-std=c11',
			'-Wall',
			'-Wextra',
			'-include', headers / 'ExportNamespace.h',
			'-I', headers,
			'-I', c_root / 'include',
			'-c', c_root / source_name,
			'-o', folder / obj_name,
		])

	receipt = {
		'sdk': sdk,
		'arch': arch,
		'archive_sha256': hashlib.sha256(combined.read_bytes()).hexdigest(),
		'namespace_symbols': len(symbols),
		'headers': str(headers),
		'archive': str(combined),
	}
	(folder / 'receipt.json').write_text(json.dumps(receipt, indent='\t') + '\n')
	return combined, headers


def package_xcframework(arch):
	device = WORK / f'appletvos-{arch}'
	simulator = WORK / f'appletvsimulator-{arch}'
	destination = PACKAGE / 'Vendor/LiveDemuxDependencies.xcframework'
	if destination.exists():
		shutil.rmtree(destination)
	destination.parent.mkdir(parents=True, exist_ok=True)
	run([
		DEVELOPER / 'usr/bin/xcodebuild',
		'-create-xcframework',
		'-library', device / 'libLiveDemuxDependencies.a',
		'-headers', device / 'Headers',
		'-library', simulator / 'libLiveDemuxDependencies.a',
		'-headers', simulator / 'Headers',
		'-output', destination,
	])


def main():
	parser = argparse.ArgumentParser()
	parser.add_argument('--sdk', choices=['appletvos', 'appletvsimulator'], default='appletvos')
	parser.add_argument('--arch', choices=['arm64', 'x86_64'], default='arm64')
	parser.add_argument('--package-only', action='store_true')
	parser.add_argument('--all', action='store_true')
	args = parser.parse_args()

	if args.all:
		extract()
		for sdk in ('appletvos', 'appletvsimulator'):
			folder, prefix = build(args.arch, sdk)
			namespace_and_package(folder, prefix, args.arch, sdk)
		package_xcframework(args.arch)
	elif args.package_only:
		package_xcframework(args.arch)
	else:
		extract()
		folder, prefix = build(args.arch, args.sdk)
		namespace_and_package(folder, prefix, args.arch, args.sdk)


if __name__ == '__main__':
	main()
