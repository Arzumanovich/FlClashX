#!/usr/bin/env ruby
# frozen_string_literal: true

# Turns the Runner project `flutter create --platforms=ios .` generates into
# FlClashX's: the app plus its packet tunnel extension, both linking the Go
# core (ios/Frameworks/FlClashCore.xcframework, from build_core.sh), sharing an
# App Group, and the app registering CorePlugin.
#
#   FLCLASH_BUNDLE_ID=com.example.flclashx ruby ios/scripts/configure_project.rb
#
# Optional: FLCLASH_TEAM_ID for signing; FLCLASH_WIDGETS=1 adds the widget
# extension (lock screen widget, Live Activity, Control Center buttons), whose
# bundle id <id>.Widgets needs its own App ID and profile to be signed.
# Idempotent: a second run changes nothing it already changed. Needs the
# xcodeproj gem (ships with CocoaPods).

require 'xcodeproj'

IOS_DIR = File.expand_path('..', __dir__)
ROOT = File.expand_path('..', IOS_DIR)
PROJECT_PATH = File.join(IOS_DIR, 'Runner.xcodeproj')
DEPLOYMENT_TARGET = ENV.fetch('IOS_DEPLOYMENT_TARGET', '15.0')
BUNDLE_ID = ENV.fetch('FLCLASH_BUNDLE_ID', 'com.follow.clashx')
EXTENSION_BUNDLE_ID = "#{BUNDLE_ID}.PacketTunnel"
APP_GROUP_ID = ENV.fetch('FLCLASH_APP_GROUP', "group.#{BUNDLE_ID}")
TEAM_ID = ENV['FLCLASH_TEAM_ID'].to_s
EXTENSION_NAME = 'PacketTunnel'
WIDGETS_NAME = 'Widgets'
WIDGETS_BUNDLE_ID = "#{BUNDLE_ID}.#{WIDGETS_NAME}"
WIDGETS = ENV['FLCLASH_WIDGETS'] == '1'
# ActivityKit's Live Activities and the accessory widget families.
WIDGETS_DEPLOYMENT_TARGET = '16.1'
CORE_FRAMEWORK = 'Frameworks/FlClashCore.xcframework'

abort "No #{PROJECT_PATH}: run `flutter create --platforms=ios .` first" unless File.directory?(PROJECT_PATH)
unless File.directory?(File.join(IOS_DIR, CORE_FRAMEWORK))
  abort "No ios/#{CORE_FRAMEWORK}: run ios/scripts/build_core.sh first"
end

version_line = File.read(File.join(ROOT, 'pubspec.yaml'))[/^version:\s*(\S+)/, 1].to_s
BUILD_NAME, BUILD_NUMBER = version_line.split('+')
BUILD_NUMBER ||= '1'

project = Xcodeproj::Project.open(PROJECT_PATH)
runner = project.targets.find { |target| target.name == 'Runner' } or abort 'No Runner target'

# A group backed by the folder of the same name under ios/, so its files
# resolve there.
def group_for(project, name)
  project.main_group.children.find { |child| child.isa == 'PBXGroup' && child.path == name } ||
    project.main_group.new_group(name, name)
end

def file_ref(group, path)
  group.files.find { |ref| ref.path == File.basename(path) } || group.new_reference(File.basename(path))
end

def add_sources(target, group, paths)
  paths.each do |path|
    ref = file_ref(group, path)
    next if target.source_build_phase.files_references.include?(ref)

    target.source_build_phase.add_file_reference(ref)
  end
end

def link(target, ref)
  return if target.frameworks_build_phase.files_references.include?(ref)

  target.frameworks_build_phase.add_file_reference(ref)
end

def system_library(project, name)
  frameworks = project.frameworks_group
  frameworks.files.find { |ref| ref.path&.end_with?(name) } ||
    frameworks.new_reference(
      name.end_with?('.tbd') ? "usr/lib/#{name}" : "System/Library/Frameworks/#{name}"
    ).tap { |ref| ref.set_source_tree('SDKROOT') }
end

# Shared sources, the core framework and system libraries.
shared_group = group_for(project, 'Shared')
shared_sources = %w[FlClashShared.swift CoreBridge.swift FlClashFeatures.swift FlClashLog.swift]
# Shared by the app and the widget extension, which has no core.
widget_shared_sources = %w[FlClashShared.swift FlClashFeatures.swift FlClashActivity.swift FlClashLog.swift]
# By path from ios/: Flutter's own "Frameworks" group has no folder behind it.
core_ref = project.files.find { |ref| ref.path == CORE_FRAMEWORK } ||
           project.main_group.new_reference(CORE_FRAMEWORK)
network_extension = system_library(project, 'NetworkExtension.framework')
resolv = system_library(project, 'libresolv.tbd')
local_authentication = system_library(project, 'LocalAuthentication.framework')

# --- Runner ---------------------------------------------------------------
runner_group = project.main_group['Runner'] or abort 'No Runner group'
add_sources(runner, runner_group, %w[CorePlugin.swift IosFeatures.swift])
add_sources(runner, shared_group, shared_sources + %w[FlClashActivity.swift])
file_ref(runner_group, 'Runner.entitlements')
[core_ref, network_extension, resolv, local_authentication].each { |ref| link(runner, ref) }

runner.build_configurations.each do |config|
  settings = config.build_settings
  settings['PRODUCT_BUNDLE_IDENTIFIER'] = BUNDLE_ID
  settings['APP_GROUP_ID'] = APP_GROUP_ID
  settings['CODE_SIGN_ENTITLEMENTS'] = 'Runner/Runner.entitlements'
  settings['IPHONEOS_DEPLOYMENT_TARGET'] = DEPLOYMENT_TARGET
  settings['FRAMEWORK_SEARCH_PATHS'] = ['$(inherited)', '$(PROJECT_DIR)/Frameworks']
  settings['DEVELOPMENT_TEAM'] = TEAM_ID unless TEAM_ID.empty?
end

# --- PacketTunnel extension ---------------------------------------------
extension = project.targets.find { |target| target.name == EXTENSION_NAME }
unless extension
  extension = project.new_target(:app_extension, EXTENSION_NAME, :ios, DEPLOYMENT_TARGET, nil, :swift)
end
extension_group = group_for(project, EXTENSION_NAME)
add_sources(extension, extension_group, %w[PacketTunnelProvider.swift TunnelMonitor.swift])
add_sources(extension, shared_group, shared_sources)
file_ref(extension_group, 'Info.plist')
file_ref(extension_group, "#{EXTENSION_NAME}.entitlements")
[core_ref, network_extension, resolv].each { |ref| link(extension, ref) }

extension.build_configurations.each do |config|
  settings = config.build_settings
  settings['PRODUCT_NAME'] = '$(TARGET_NAME)'
  settings['PRODUCT_BUNDLE_IDENTIFIER'] = EXTENSION_BUNDLE_ID
  settings['APP_GROUP_ID'] = APP_GROUP_ID
  settings['INFOPLIST_FILE'] = "#{EXTENSION_NAME}/Info.plist"
  settings['GENERATE_INFOPLIST_FILE'] = 'NO'
  settings['CODE_SIGN_ENTITLEMENTS'] = "#{EXTENSION_NAME}/#{EXTENSION_NAME}.entitlements"
  settings['CODE_SIGN_STYLE'] = 'Automatic'
  settings['IPHONEOS_DEPLOYMENT_TARGET'] = DEPLOYMENT_TARGET
  settings['TARGETED_DEVICE_FAMILY'] = '1,2'
  settings['SWIFT_VERSION'] = '5.0'
  settings['SKIP_INSTALL'] = 'YES'
  settings['ENABLE_BITCODE'] = 'NO'
  settings['FRAMEWORK_SEARCH_PATHS'] = ['$(inherited)', '$(PROJECT_DIR)/Frameworks']
  settings['LD_RUNPATH_SEARCH_PATHS'] = [
    '$(inherited)', '@executable_path/Frameworks', '@executable_path/../../Frameworks'
  ]
  # The app's version comes from Flutter's Generated.xcconfig, which this
  # target does not include (it would pull the app's pods in as well).
  settings['FLUTTER_BUILD_NAME'] = BUILD_NAME
  settings['FLUTTER_BUILD_NUMBER'] = BUILD_NUMBER
  settings['DEVELOPMENT_TEAM'] = TEAM_ID unless TEAM_ID.empty?
end

# --- Embed the extension in the app --------------------------------------
runner.add_dependency(extension) unless runner.dependencies.any? { |dep| dep.target == extension }
embed = runner.copy_files_build_phases.find { |phase| phase.name == 'Embed App Extensions' }
unless embed
  embed = runner.new_copy_files_build_phase('Embed App Extensions')
  embed.dst_subfolder_spec = Xcodeproj::Constants::COPY_FILES_BUILD_PHASE_DESTINATIONS[:plug_ins]
end
unless embed.files_references.include?(extension.product_reference)
  build_file = embed.add_file_reference(extension.product_reference)
  build_file.settings = { 'ATTRIBUTES' => ['RemoveHeadersOnCopy'] }
end
# Flutter's "Thin Binary" script reads the finished app; an embed after it
# makes a dependency cycle in the new build system.
thin = runner.build_phases.find { |phase| phase.respond_to?(:name) && phase.name == 'Thin Binary' }
if thin && runner.build_phases.index(embed) > runner.build_phases.index(thin)
  runner.build_phases.delete(embed)
  runner.build_phases.insert(runner.build_phases.index(thin), embed)
end

# --- Widgets extension (optional) -----------------------------------------
widgets = project.targets.find { |target| target.name == WIDGETS_NAME }
if WIDGETS
  unless widgets
    widgets = project.new_target(:app_extension, WIDGETS_NAME, :ios, WIDGETS_DEPLOYMENT_TARGET, nil, :swift)
  end
  widgets_group = group_for(project, WIDGETS_NAME)
  add_sources(widgets, widgets_group, %w[FlClashWidgets.swift VpnIntents.swift])
  add_sources(widgets, shared_group, widget_shared_sources)
  file_ref(widgets_group, 'Info.plist')
  file_ref(widgets_group, "#{WIDGETS_NAME}.entitlements")
  %w[WidgetKit.framework SwiftUI.framework ActivityKit.framework AppIntents.framework].each do |name|
    link(widgets, system_library(project, name))
  end
  # The Control Center toggle's intent runs in the app's process.
  add_sources(runner, widgets_group, %w[VpnIntents.swift])

  widgets.build_configurations.each do |config|
    settings = config.build_settings
    settings['PRODUCT_NAME'] = '$(TARGET_NAME)'
    settings['PRODUCT_BUNDLE_IDENTIFIER'] = WIDGETS_BUNDLE_ID
    settings['APP_GROUP_ID'] = APP_GROUP_ID
    settings['INFOPLIST_FILE'] = "#{WIDGETS_NAME}/Info.plist"
    settings['GENERATE_INFOPLIST_FILE'] = 'NO'
    settings['CODE_SIGN_ENTITLEMENTS'] = "#{WIDGETS_NAME}/#{WIDGETS_NAME}.entitlements"
    settings['CODE_SIGN_STYLE'] = 'Automatic'
    settings['IPHONEOS_DEPLOYMENT_TARGET'] = WIDGETS_DEPLOYMENT_TARGET
    settings['TARGETED_DEVICE_FAMILY'] = '1,2'
    settings['SWIFT_VERSION'] = '5.0'
    settings['SKIP_INSTALL'] = 'YES'
    settings['ENABLE_BITCODE'] = 'NO'
    settings['LD_RUNPATH_SEARCH_PATHS'] = [
      '$(inherited)', '@executable_path/Frameworks', '@executable_path/../../Frameworks'
    ]
    settings['FLUTTER_BUILD_NAME'] = BUILD_NAME
    settings['FLUTTER_BUILD_NUMBER'] = BUILD_NUMBER
    settings['DEVELOPMENT_TEAM'] = TEAM_ID unless TEAM_ID.empty?
  end

  runner.add_dependency(widgets) unless runner.dependencies.any? { |dep| dep.target == widgets }
  unless embed.files_references.include?(widgets.product_reference)
    build_file = embed.add_file_reference(widgets.product_reference)
    build_file.settings = { 'ATTRIBUTES' => ['RemoveHeadersOnCopy'] }
  end
elsif widgets
  abort 'The project has a Widgets target from an earlier run with FLCLASH_WIDGETS=1: run flutter create on a clean ios/ again'
end

project.build_configurations.each do |config|
  config.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = DEPLOYMENT_TARGET
end

# With no team the build is for sideloading, which re-signs every bundle; an
# extension with entitlements would otherwise demand a team even under
# `flutter build ios --no-codesign`.
if TEAM_ID.empty?
  [runner, extension, widgets].compact.each do |target|
    target.build_configurations.each do |config|
      config.build_settings['CODE_SIGNING_ALLOWED'] = 'NO'
      config.build_settings['CODE_SIGNING_REQUIRED'] = 'NO'
      config.build_settings['CODE_SIGN_IDENTITY'] = ''
    end
  end
end
project.save

# --- Runner's Info.plist ---------------------------------------------------
info_path = File.join(IOS_DIR, 'Runner', 'Info.plist')
info = Xcodeproj::Plist.read_from_path(info_path)
info['CFBundleDisplayName'] = 'FlClashX'
info['FlClashAppGroup'] = '$(APP_GROUP_ID)'
info['ITSAppUsesNonExemptEncryption'] = false
info['NSCameraUsageDescription'] ||= 'Scan a subscription QR code.'
info['NSPhotoLibraryUsageDescription'] ||= 'Read a subscription QR code from a picture.'
info['NSLocalNetworkUsageDescription'] ||= 'Test connections to devices on your network.'
info['NSFaceIDUsageDescription'] ||= 'Unlock FlClashX and show subscription links.'
if WIDGETS
  info['NSSupportsLiveActivities'] = true
else
  info.delete('NSSupportsLiveActivities')
end
schemes = %w[clash clashmeta flclash flclashx clashx]
info['CFBundleURLTypes'] = [
  { 'CFBundleURLName' => BUNDLE_ID, 'CFBundleURLSchemes' => schemes }
]
Xcodeproj::Plist.write_to_path(info, info_path)

# --- Register CorePlugin with the engine ----------------------------------
delegate_path = File.join(IOS_DIR, 'Runner', 'AppDelegate.swift')
delegate = File.read(delegate_path)
unless delegate.include?('CorePlugin.register')
  pattern = /^(\s*)GeneratedPluginRegistrant\.register\(with:\s*([^)]+)\)\s*$/
  match = delegate.match(pattern) or abort 'AppDelegate.swift: no GeneratedPluginRegistrant.register call to follow'
  indent, registry = match[1], match[2].strip
  delegate.sub!(pattern) { "#{$&}\n#{indent}CorePlugin.register(with: #{registry})" }
  File.write(delegate_path, delegate)
end

# --- CocoaPods platform ------------------------------------------------------
podfile_path = File.join(IOS_DIR, 'Podfile')
if File.exist?(podfile_path)
  podfile = File.read(podfile_path)
  updated = podfile.sub(/^#?\s*platform :ios, '[\d.]+'/, "platform :ios, '#{DEPLOYMENT_TARGET}'")
  File.write(podfile_path, updated) if updated != podfile
end

puts "Configured Runner (#{BUNDLE_ID}) and #{EXTENSION_NAME} (#{EXTENSION_BUNDLE_ID}), group #{APP_GROUP_ID}"
puts WIDGETS ? "With #{WIDGETS_NAME} (#{WIDGETS_BUNDLE_ID})" : "Without #{WIDGETS_NAME} (FLCLASH_WIDGETS is not 1)"
