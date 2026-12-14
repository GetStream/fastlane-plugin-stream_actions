describe Fastlane do
  describe 'Current Branch Action' do
    let(:action) { Fastlane::Actions::CurrentBranchAction }

    it 'reads the head branch of the pull request' do
      allow(action).to receive(:sh).and_return("release/1.2.3\n")

      branch = Fastlane::FastFile.new.parse("lane :test do
        current_branch(pr_num: '42')
      end").runner.execute(:test)

      expect(branch).to eq('release/1.2.3')
      expect(action).to have_received(:sh).with('gh', 'pr', 'view', '42', '--json', 'headRefName', '-q', '.headRefName')
    end
  end
end
