project('hdiff', meson_version: '>=1.3.0', default_options: ['buildtype=release'])

cargo = find_program('cargo')
swift = find_program('swift', required: get_option('desktop'))
source = meson.project_source_root()
build = meson.project_build_root()
system = host_machine.system()
if system not in ['linux', 'darwin']
  error('hdiff supports Linux and macOS')
endif

release = get_option('buildtype') in ['release', 'minsize']
profile = release ? 'release' : 'debug'
core_dir = build / (system == 'darwin' ? 'macos-rust' : 'linux-core')
env = {'HDIFF_TARGET_DIR': build, 'CARGO': cargo.full_path(), 'CARGO_TARGET_DIR': core_dir}
if not get_option('debug')
  env += {
    'CARGO_INCREMENTAL': '0',
    'CARGO_PROFILE_DEV_DEBUG': 'line-tables-only',
    'CARGO_PROFILE_TEST_DEBUG': 'line-tables-only',
  }
endif
if system == 'linux' and import('fs').is_file('/usr/bin/pkg-config')
  env += {'PKG_CONFIG': '/usr/bin/pkg-config'}
endif

if get_option('desktop')
  platform = system == 'darwin' ? 'macos' : 'linux'
  driver = files(platform / 'build.sh')
  sh = find_program('sh')
  desktop = custom_target('desktop',
    output: 'desktop.stamp',
    command: [sh, '-ec', '"$1" "$2"; touch "$3"', 'sh', driver, profile, '@OUTPUT@'],
    build_always_stale: true, build_by_default: true, console: true,
    env: env + {'HDIFF_SWIFT': swift.full_path()},
  )
  test('desktop', driver, args: ['test'], env: env + {'HDIFF_SWIFT': swift.full_path()},
    workdir: source, suite: 'swift', timeout: 600)
  if system == 'linux'
    run_target('run', command: [sh, '-c', 'exec "$1"', 'sh', build / profile / 'hdiff'],
      depends: desktop)
  else
    run_target('run', command: [find_program('open'), build / 'macos/hdiff.app'],
      depends: desktop)
  endif
else
  core_profile = system == 'linux' or release ? 'release' : 'debug'
  archive = core_dir / core_profile / 'libhdiff.a'
  sh = find_program('sh')
  custom_target('engine',
    output: 'engine.stamp',
    command: [sh, '-ec', 'cd "$1"; shift; output="$1"; shift; "$@"; touch "$output"',
              'sh', source, build / 'engine.stamp', cargo, 'build', '--locked', '--lib',
              '--features', 'bridge', (core_profile == 'release' ? ['--release'] : [])],
    build_always_stale: true, build_by_default: true, console: true, env: env,
  )
  message('Rust archive: ' + archive)
endif

test('engine', cargo, args: ['test', '--locked', '--all-features'],
  env: env, workdir: source, suite: 'rust', timeout: 600)
if swift.found()
  test('shared-swift', swift,
    args: ['test', '--package-path', source / 'shared-swift', '--scratch-path', build / 'shared-swift-tests'],
    workdir: source, suite: 'swift', timeout: 300)
endif
