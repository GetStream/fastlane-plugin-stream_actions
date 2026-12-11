require 'tmpdir'

describe Fastlane do
  describe Fastlane::FastFile do
    describe 'Publish iOS SDK Action' do
      let(:dir) { Dir.mktmpdir }
      let(:sbom) { File.join(dir, 'sdk-4.103.0.cdx.json').tap { |path| File.write(path, '{}') } }
      let(:release) { { 'id' => 42, 'upload_url' => 'https://uploads.github.com/repos/GetStream/sdk/releases/42/assets{?name,label}' } }

      before do
        allow(Fastlane::Actions::GitTagExistsAction).to receive(:run).and_return(false)
        allow(Fastlane::Actions::CurrentBranchAction).to receive(:run).and_return('v4')
        allow(Fastlane::Actions::SetGithubReleaseAction).to receive(:run).and_return(release)
        allow(Fastlane::Actions::GithubApiAction).to receive(:run)
      end

      after { FileUtils.rm_rf(dir) }

      def publish(options = '')
        described_class.new.parse("lane :test do
          publish_ios_sdk(
            version: '4.103.0',
            github_repo: 'GetStream/sdk',
            github_token: 'token',
            changelog: 'changes',
            skip_branch_check: true,
            skip_git_status_check: true#{options}
          )
        end").runner.execute(:test)
      end

      def release_params
        params = nil
        expect(Fastlane::Actions::SetGithubReleaseAction).to have_received(:run) { |p| params = p }
        params
      end

      def api_params
        params = nil
        expect(Fastlane::Actions::GithubApiAction).to have_received(:run) { |p| params = p }
        params
      end

      it 'publishes the release right away by default' do
        publish

        expect(release_params[:is_draft]).to be(false)
        expect(Fastlane::Actions::GithubApiAction).not_to have_received(:run)
      end

      it 'publishes the release without marking it as Latest' do
        publish(', make_latest: false')

        expect(release_params[:is_draft]).to be(true)
        expect(api_params[:http_method]).to eq('PATCH')
        expect(api_params[:path]).to eq('repos/GetStream/sdk/releases/42')
        expect(api_params[:body]).to eq({ draft: false, make_latest: 'false' })
      end

      # GitHub App tokens do not authenticate with the Basic scheme of `api_token`.
      it 'sends the token as a Bearer token' do
        publish(', make_latest: false')

        expect(release_params[:api_bearer]).to eq('token')
        expect(release_params._values).not_to have_key(:api_token)
        expect(api_params[:api_bearer]).to eq('token')
        expect(api_params._values).not_to have_key(:api_token)
      end

      # CocoaPods Trunk is read-only, so the action no longer pushes podspecs.
      it 'does not accept podspecs' do
        expect { publish(", podspec_names: ['SDK']") }.to raise_error(FastlaneCore::Interface::FastlaneError, /podspec_names/)
        expect(Fastlane::Actions::SetGithubReleaseAction).not_to have_received(:run)
      end

      it 'attaches no SBOM by default' do
        allow(Fastlane::Actions::GenerateSbomAction).to receive(:run)

        publish

        expect(Fastlane::Actions::GenerateSbomAction).not_to have_received(:run)
        expect(Fastlane::Actions::GithubApiAction).not_to have_received(:run)
        expect(release_params[:upload_assets]).to be_nil
      end

      # `set_github_release` fails when an upload does, after it created the release, so it does not get the SBOM.
      it 'uploads the SBOM to the release that was created' do
        allow(Fastlane::Actions::GenerateSbomAction).to receive(:run).and_return(sbom)

        publish(", sbom: true, upload_assets: ['/tmp/SDK.zip']")

        expect(release_params[:upload_assets]).to eq(['/tmp/SDK.zip'])
        expect(api_params[:http_method]).to eq('POST')
        expect(api_params[:url]).to eq('https://uploads.github.com/repos/GetStream/sdk/releases/42/assets?name=sdk-4.103.0.cdx.json')
        expect(api_params[:raw_body]).to eq('{}')
        expect(api_params[:api_bearer]).to eq('token')
      end

      it 'uploads the SBOM to a draft before publishing it' do
        requests = []
        allow(Fastlane::Actions::GenerateSbomAction).to receive(:run).and_return(sbom)
        allow(Fastlane::Actions::GithubApiAction).to receive(:run) { |params| requests << params[:http_method] }

        publish(', sbom: true, make_latest: false')

        expect(requests).to eq(%w[POST PATCH])
      end

      # The SBOM must not hold up a release.
      it 'publishes the release without the SBOM when it cannot be generated' do
        allow(Fastlane::Actions::GenerateSbomAction).to receive(:run).and_raise(FastlaneCore::Interface::FastlaneError.new, 'swift failed')

        publish(', sbom: true')

        expect(release_params[:upload_assets]).to be_nil
        expect(Fastlane::Actions::GithubApiAction).not_to have_received(:run)
      end

      it 'publishes the release without the SBOM when it cannot be uploaded' do
        requests = []
        allow(Fastlane::Actions::GenerateSbomAction).to receive(:run).and_return(sbom)
        allow(Fastlane::Actions::GithubApiAction).to receive(:run) do |params|
          requests << params[:http_method]
          params[:error_handlers]['*'].call({ status: 502 }) if params[:url]
        end

        expect { publish(', sbom: true, make_latest: false') }.not_to raise_error
        expect(requests).to eq(%w[POST PATCH])
      end

      it 'publishes the release without the SBOM when the release has no upload URL' do
        allow(Fastlane::Actions::GenerateSbomAction).to receive(:run).and_return(sbom)
        allow(Fastlane::Actions::SetGithubReleaseAction).to receive(:run).and_return({ 'id' => 42 })

        expect { publish(', sbom: true') }.not_to raise_error
        expect(Fastlane::Actions::GithubApiAction).not_to have_received(:run)
      end

      it 'fails when the draft release was not created' do
        allow(Fastlane::Actions::SetGithubReleaseAction).to receive(:run).and_return(nil)

        expect { publish(', make_latest: false') }.to raise_error(FastlaneCore::Interface::FastlaneError, /Failed to create the GitHub release/)
        expect(Fastlane::Actions::GithubApiAction).not_to have_received(:run)
      end
    end
  end
end
