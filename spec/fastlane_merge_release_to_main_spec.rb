describe Fastlane do
  describe 'Merge Release To Main Action' do
    describe '.run' do
      let(:action) { Fastlane::Actions::MergeReleaseToMainAction }
      let(:pr) { { 'headRepository' => { 'name' => 'sdk' }, 'headRepositoryOwner' => { 'login' => 'GetStream' }, 'isCrossRepository' => false } }

      before do
        allow(Fastlane::Actions::EnsureGitStatusCleanAction).to receive(:run)
        allow(Fastlane::Actions::IsCiAction).to receive(:run).and_return(true)
        allow(Fastlane::Actions::PrCommentAction).to receive(:run)
        allow(action).to receive(:sh) do |*args|
          if args[0..2] == %w[gh pr view]
            pr.to_json
          elsif args[0..1] == %w[gh api]
            "admin\n"
          else
            ''
          end
        end
      end

      def merge(branch)
        allow(Fastlane::Actions::CurrentBranchAction).to receive(:run).and_return(branch)
        Fastlane::FastFile.new.parse("lane :test do
          merge_release_to_main(author: 'octocat', github_repo: 'GetStream/sdk', pr_num: '42')
        end").runner.execute(:test)
      end

      it 'merges a valid release branch into main' do
        merge('release/1.2.3')

        expect(action).to have_received(:sh).with('gh', 'pr', 'view', '42', '--json', 'headRepository,headRepositoryOwner,isCrossRepository', hash_including(print_command_output: false))
        expect(action).to have_received(:sh).with('git', 'checkout', 'release/1.2.3')
        expect(action).to have_received(:sh).with('git', 'pull', 'origin', 'release/1.2.3', '--ff-only')
        expect(action).to have_received(:sh).with('git', 'merge', 'release/1.2.3', '--ff-only')
        expect(action).to have_received(:sh).with('git push origin main')
      end

      it 'rejects a branch name with shell characters' do
        Dir.mktmpdir do |dir|
          Dir.chdir(dir) do
            expect { merge('release/x$(touch PWNED)') }.to raise_error(FastlaneCore::Interface::FastlaneError, /does not match the release branch pattern/)
            expect(File).not_to exist(File.join(dir, 'PWNED'))
          end
        end
        expect(action).not_to have_received(:sh).with('git', any_args)
      end

      ['main', 'release/', 'release/1.2.3 main', 'release/1.2.3;ls', 'feature/release/1.2.3', "release/1.2.3\nmain"].each do |branch|
        it "rejects #{branch.inspect}" do
          expect { merge(branch) }.to raise_error(FastlaneCore::Interface::FastlaneError, /does not match the release branch pattern/)
        end
      end

      it 'refuses a pull request from another repository' do
        pr['isCrossRepository'] = true
        pr['headRepositoryOwner'] = { 'login' => 'someone' }

        expect { merge('release/1.2.3') }.to raise_error(FastlaneCore::Interface::FastlaneError, %r{has to come from a branch of GetStream/sdk})
        expect(action).not_to have_received(:sh).with('git', any_args)
      end

      it 'refuses a pull request whose head repository is not the base repository' do
        pr['headRepository'] = { 'name' => 'other' }

        expect { merge('release/1.2.3') }.to raise_error(FastlaneCore::Interface::FastlaneError, /has to come from a branch/)
      end
    end

    describe '.ensure_author_is_repo_admin' do
      def check(permission, author: 'octocat', github_repo: 'GetStream/sdk')
        allow(Fastlane::Actions::MergeReleaseToMainAction).to receive(:sh).and_return("#{permission}\n")
        Fastlane::Actions::MergeReleaseToMainAction.ensure_author_is_repo_admin(author: author, github_repo: github_repo)
      end

      it 'passes for a repo admin' do
        expect { check('admin') }.not_to raise_error
        expect(Fastlane::Actions::MergeReleaseToMainAction).to have_received(:sh).with(
          'gh', 'api', 'repos/GetStream/sdk/collaborators/octocat/permission', '--jq', '.permission',
          hash_including(print_command_output: false)
        )
      end

      %w[write maintain read none].each do |permission|
        it "fails for #{permission} access" do
          expect { check(permission) }.to raise_error(FastlaneCore::Interface::FastlaneError, /needs admin access/)
        end
      end

      it 'fails when the API call fails' do
        expect { check('{"message":"Not Found","status":"404"}') }.to raise_error(FastlaneCore::Interface::FastlaneError, /needs admin access/)
      end

      it 'fails when the author is not set' do
        expect { check('admin', author: nil) }.to raise_error(FastlaneCore::Interface::FastlaneError, /author is not set/)
      end

      it 'fails when the repo is not set' do
        expect { check('admin', github_repo: '') }.to raise_error(FastlaneCore::Interface::FastlaneError, /repo is not set/)
      end
    end
  end
end
