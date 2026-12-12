# Modified by Polyglot Contributors (2026) from hlwhl/webview_cef (Apache-2.0):
# CocoaPods framework path quoting and SwiftPM compatibility updates.

# webview_cef — macOS multi-process helper installer.
#
# Call from your macOS Podfile's post_install hook to make CEF run multi-process.
# It adds an "Embed CEF Helpers" run-script build phase to your app (Runner)
# target; that phase clones the prebuilt CEF helper into the five sub-process
# .app bundles inside your app's Frameworks dir on every build. No manual Xcode
# changes are required.
#
#   post_install do |installer|
#     installer.pods_project.targets.each do |target|
#       flutter_additional_macos_build_settings(target)
#     end
#     require File.expand_path(
#       'Flutter/ephemeral/.symlinks/plugins/webview_cef/macos/embed_cef_helpers.rb', __dir__)
#     WebviewCEF.install_helper_phase(installer)
#   end
#
# Without this hook the plugin still works, but falls back to single-process.
module WebviewCEF
  PHASE_NAME = 'Embed CEF Helpers'.freeze
  SCRIPT = 'bash "${SRCROOT}/Flutter/ephemeral/.symlinks/plugins/webview_cef/macos/scripts/embed_cef_helpers.sh"'.freeze

  def self.install_helper_phase(installer)
    installer.aggregate_targets.each do |aggregate|
      project = aggregate.user_project
      next unless project

      aggregate.user_targets.each do |target|
        # Only application targets get a bundle to embed helpers into.
        next unless target.product_type == 'com.apple.product-type.application'

        # Idempotent: remove a previous phase before re-adding. Use
        # remove_from_project (not delete_if) so the underlying
        # PBXShellScriptBuildPhase object is deleted from the project graph, not
        # just detached from buildPhases — otherwise every `pod install` (Flutter
        # runs it routinely) leaves an orphaned phase object behind and the
        # tracked project.pbxproj grows unboundedly.
        target.build_phases
              .select { |ph| ph.respond_to?(:name) && ph.name == PHASE_NAME }
              .each(&:remove_from_project)

        phase = target.new_shell_script_build_phase(PHASE_NAME)
        phase.shell_path = '/bin/bash'
        phase.shell_script = SCRIPT
        # Runs every build; cloning is cheap and keeps helpers in sync.
        phase.always_out_of_date = '1' if phase.respond_to?(:always_out_of_date=)
        puts "webview_cef: added '#{PHASE_NAME}' phase to target '#{target.name}'."
      end

      project.save

      # CocoaPods splits spaces in 'Chromium Embedded Framework' inside
      # OTHER_LDFLAGS (`Embedded Framework -framework "Chromium"`). Restore the
      # quoted framework flag so clang links cleanly on Xcode/CocoaPods 1.16+.
      aggregate.xcconfigs.each_key do |config_name|
        xcconfig_path = aggregate.xcconfig_path(config_name)
        next unless File.exist?(xcconfig_path)
        content = File.read(xcconfig_path)
        fixed = content.gsub(
          'Embedded Framework -framework "Chromium"',
          '-framework "Chromium Embedded Framework"'
        )
        File.write(xcconfig_path, fixed) if fixed != content
      end
    end
  end
end
