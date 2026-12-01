#!/usr/bin/env ruby
# Registers custom Swift handlers and Runner.entitlements into Runner.xcodeproj
require 'xcodeproj'

proj_path = File.expand_path('../ios/Runner.xcodeproj', __dir__)
project = Xcodeproj::Project.open(proj_path)
target = project.targets.find { |t| t.name == 'Runner' }
raise 'Runner target not found' unless target

runner_group = project.main_group.find_subpath('Runner', true)

%w[AirPlayCastHandler.swift ChromecastHandler.swift].each do |file_name|
  existing = runner_group.files.find { |f| f.path == file_name || f.name == file_name }
  file_ref = existing || runner_group.new_file(file_name)
  unless target.source_build_phase.files_references.include?(file_ref)
    target.add_file_references([file_ref])
  end
end

ent_name = 'Runner.entitlements'
unless runner_group.files.any? { |f| f.path == ent_name || f.name == ent_name }
  runner_group.new_file(ent_name)
end

target.build_configurations.each do |config|
  config.build_settings['CODE_SIGN_ENTITLEMENTS'] = 'Runner/Runner.entitlements'
  config.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = '13.0'
end

project.save
puts 'Successfully patched Runner.xcodeproj with AirPlay/Chromecast handlers & entitlements.'
