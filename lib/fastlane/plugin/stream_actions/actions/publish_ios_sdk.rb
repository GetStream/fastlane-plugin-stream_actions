module Fastlane
  module Actions
    class PublishIosSdkAction < Action
      def self.run(params)
        version_number = params[:version]

        ensure_everything_is_set_up(params)
        ensure_release_tag_is_new(version_number)

        changes =
          if params[:use_changelog]
            params[:changelog] || other_action.read_changelog(version: version_number, changelog_path: params[:changelog_path])
          else
            version_number
          end

        make_latest = params[:make_latest]
        sbom = generate_sbom(params) if params[:sbom]
        release = other_action.set_github_release(
          repository_name: params[:github_repo],
          # `api_bearer`, because GitHub App tokens do not authenticate with the Basic scheme of `api_token`.
          api_bearer: params[:github_token],
          name: version_number,
          tag_name: version_number,
          description: changes,
          commitish: other_action.current_branch,
          upload_assets: params[:upload_assets],
          is_prerelease: version_number.downcase.include?('beta'),
          is_draft: !make_latest
        )
        attach_sbom(params, release, sbom) if sbom
        publish_without_marking_latest(params, release) unless make_latest

        UI.success("Github release v#{version_number} has been published 🚢")
      end

      # The SBOM must not hold up a release, so a failure is reported and the release goes on without it.
      def self.generate_sbom(params)
        other_action.generate_sbom(version: params[:version], github_repo: params[:github_repo])
      rescue StandardError => e
        UI.important("No SBOM attached to the release: #{e.message}")
        nil
      end

      # `set_github_release` creates the release before it uploads assets and fails when an upload does,
      # so the SBOM is uploaded here, where a failure cannot leave a release half published.
      def self.attach_sbom(params, release, sbom)
        UI.user_error!('the release has no upload URL') unless release.kind_of?(Hash) && release['upload_url']

        other_action.github_api(
          api_bearer: params[:github_token],
          http_method: 'POST',
          url: "#{release['upload_url'].partition('{').first}?name=#{URI.encode_www_form_component(File.basename(sbom))}",
          headers: { 'Content-Type' => 'application/json' },
          raw_body: File.read(sbom),
          # Without a handler `github_api` prints the request headers, which hold the token.
          error_handlers: { '*' => proc { |result| UI.user_error!("GitHub responded with #{result[:status]}") } }
        )
        UI.success("Attached #{File.basename(sbom)} to the release")
      rescue StandardError => e
        UI.important("No SBOM attached to the release: #{e.message}")
      end

      def self.ensure_everything_is_set_up(params)
        other_action.ensure_git_branch(branch: 'main') unless params[:skip_branch_check]
        other_action.ensure_git_status_clean unless params[:skip_git_status_check]
      end

      # GitHub marks a release as Latest when it is created, so a release that must not be Latest
      # (e.g. a patch of an older major version) is created as a draft and published with `make_latest: false`.
      def self.publish_without_marking_latest(params, release)
        UI.user_error!('Failed to create the GitHub release') unless release.kind_of?(Hash) && release['id']

        other_action.github_api(
          api_bearer: params[:github_token],
          http_method: 'PATCH',
          path: "repos/#{params[:github_repo]}/releases/#{release['id']}",
          body: { draft: false, make_latest: 'false' }
        )
      end

      def self.ensure_release_tag_is_new(version_number)
        if other_action.git_tag_exists(tag: version_number)
          UI.user_error!("Tag for version #{version_number} already exists!")
        else
          UI.success("Ignore the red warning above. Tag for version #{version_number} is alright!")
        end
      end

      #####################################################
      # @!group Documentation
      #####################################################

      def self.description
        'Publish iOS SDKs'
      end

      def self.available_options
        [
          FastlaneCore::ConfigItem.new(
            key: :version,
            description: 'Release version (not required if release type is set)'
          ),
          FastlaneCore::ConfigItem.new(
            key: :sdk_names,
            description: 'SDK names to release (deprecated)',
            is_string: false,
            optional: true
          ),
          FastlaneCore::ConfigItem.new(
            env_name: 'GITHUB_REPOSITORY',
            key: :github_repo,
            description: 'Github repository name'
          ),
          FastlaneCore::ConfigItem.new(
            env_name: 'GITHUB_TOKEN',
            key: :github_token,
            description: 'GITHUB_TOKEN environment variable'
          ),
          FastlaneCore::ConfigItem.new(
            key: :skip_branch_check,
            description: 'Skip branch check',
            is_string: false,
            optional: true
          ),
          FastlaneCore::ConfigItem.new(
            key: :skip_git_status_check,
            description: 'Skip git status check',
            is_string: false,
            optional: true
          ),
          FastlaneCore::ConfigItem.new(
            key: :use_changelog,
            description: 'Use the changelog as a testflight instructions',
            is_string: false,
            default_value: true
          ),
          FastlaneCore::ConfigItem.new(
            key: :changelog_path,
            env_name: 'FL_CHANGELOG_PATH',
            description: 'The path to your project CHANGELOG.md',
            is_string: true,
            default_value: './CHANGELOG.md'
          ),
          FastlaneCore::ConfigItem.new(
            key: :changelog,
            description: 'Static changelog',
            is_string: true,
            optional: true
          ),
          FastlaneCore::ConfigItem.new(
            key: :make_latest,
            description: 'Mark the GitHub release as Latest? Pass false for releases of an older major version',
            is_string: false,
            optional: true,
            default_value: true
          ),
          FastlaneCore::ConfigItem.new(
            key: :upload_assets,
            description: 'Path to assets to be uploaded with the release',
            is_string: false,
            optional: true
          ),
          FastlaneCore::ConfigItem.new(
            key: :sbom,
            description: 'Attach a CycloneDX SBOM of the Swift package to the release (see generate_sbom). A failure is reported and the release goes on without it',
            is_string: false,
            optional: true,
            default_value: false
          )
        ]
      end

      def self.is_supported?(platform)
        [:ios].include?(platform)
      end
    end
  end
end
