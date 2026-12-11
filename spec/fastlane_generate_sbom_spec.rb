require 'tmpdir'

describe Fastlane do
  describe Fastlane::FastFile do
    describe 'Generate SBOM Action' do
      let(:dir) { Dir.mktmpdir }
      let(:output) { File.join(dir, 'sbom.json') }
      let(:status) { instance_double(Process::Status, success?: true) }
      let(:manifest) do
        {
          'products' => [
            { 'name' => 'SDK', 'type' => { 'library' => ['automatic'] }, 'targets' => ['SDK'] },
            { 'name' => 'tool', 'type' => { 'executable' => nil }, 'targets' => ['Tool'] }
          ],
          'targets' => [
            { 'name' => 'SDK', 'dependencies' => [{ 'byName' => ['Core', nil] }] },
            { 'name' => 'Core', 'dependencies' => [{ 'product' => ['Kit', 'kit', nil, nil] }] },
            { 'name' => 'Tool', 'dependencies' => [{ 'product' => ['Docs', 'swift-docc-plugin', nil, nil] }] }
          ]
        }
      end
      let(:tree) do
        {
          'dependencies' => [
            {
              'identity' => 'kit', 'url' => 'https://github.com/acme/kit.git', 'version' => '1.2.0',
              'dependencies' => [
                { 'identity' => 'pinned', 'url' => 'https://github.com/acme/pinned', 'version' => 'unspecified', 'dependencies' => [] }
              ]
            },
            { 'identity' => 'swift-docc-plugin', 'url' => 'https://github.com/apple/swift-docc-plugin', 'version' => '1.0.0', 'dependencies' => [] }
          ]
        }
      end

      before do
        allow(Open3).to receive(:capture3) do |*command|
          json = command.include?('dump-package') ? manifest : tree
          [JSON.generate(json), '', status]
        end
        File.write(File.join(dir, 'Package.resolved'), JSON.generate('pins' => [{ 'identity' => 'pinned', 'state' => { 'revision' => 'abc123' } }]))
      end

      after { FileUtils.rm_rf(dir) }

      def generate(vendored: File.join(dir, 'vendored.json'))
        described_class.new.parse("lane :test do
          generate_sbom(
            version: '5.0.0',
            github_repo: 'GetStream/stream-sdk',
            package_path: '#{dir}',
            vendored_dependencies_path: '#{vendored}',
            output: '#{output}'
          )
        end").runner.execute(:test)
        JSON.parse(File.read(output))
      end

      def purls(bom)
        bom['components'].map { |component| component['purl'] }
      end

      it 'lists the packages that the library products use, with their dependencies' do
        bom = generate

        expect(bom['bomFormat']).to eq('CycloneDX')
        expect(bom['specVersion']).to eq('1.6')
        expect(bom['metadata']['component']['purl']).to eq('pkg:swift/github.com/GetStream/stream-sdk@5.0.0')
        expect(purls(bom)).to contain_exactly('pkg:swift/github.com/acme/kit@1.2.0', 'pkg:swift/github.com/acme/pinned@abc123')
      end

      it 'leaves out packages that only other products use' do
        expect(purls(generate)).not_to include(a_string_including('swift-docc-plugin'))
      end

      it 'lists a package whose product a target names without the package' do
        manifest['targets'][1]['dependencies'] = [{ 'byName' => ['Kit', nil] }]

        expect(purls(generate)).to include('pkg:swift/github.com/acme/kit@1.2.0')
      end

      it 'lists a package that the manifest gives a name other than its identity' do
        manifest['dependencies'] = [{ 'sourceControl' => [{ 'identity' => 'kit', 'nameForTargetDependencyResolutionOnly' => 'KitSDK' }] }]
        manifest['targets'][1]['dependencies'] = [{ 'product' => ['Kit', 'KitSDK', nil, nil] }]

        expect(purls(generate)).to include('pkg:swift/github.com/acme/kit@1.2.0')
      end

      # An SBOM that leaves out a dependency is worse than none.
      it 'fails when a package that a target uses is not among the resolved packages' do
        manifest['targets'][1]['dependencies'] = [{ 'product' => ['Gone', 'gone', nil, nil] }]

        expect { generate }.to raise_error(FastlaneCore::Interface::FastlaneError, /gone/)
      end

      it 'uses the resolved commit for a package without a version' do
        pinned = generate['components'].find { |component| component['name'] == 'pinned' }

        expect(pinned['version']).to eq('abc123')
      end

      it 'records the dependency graph' do
        dependencies = generate['dependencies'].map { |entry| [entry['ref'], entry['dependsOn']] }.to_h

        expect(dependencies['pkg:swift/github.com/GetStream/stream-sdk@5.0.0']).to eq(['pkg:swift/github.com/acme/kit@1.2.0'])
        expect(dependencies['pkg:swift/github.com/acme/kit@1.2.0']).to eq(['pkg:swift/github.com/acme/pinned@abc123'])
      end

      it 'adds the vendored libraries' do
        vendored = File.join(dir, 'vendored.json')
        File.write(vendored, JSON.generate('Gif' => { 'version' => '5.4.2', 'purl' => 'pkg:swift/github.com/acme/gif' }))

        gif = generate(vendored: vendored)['components'].find { |component| component['name'] == 'Gif' }

        expect(gif['purl']).to eq('pkg:swift/github.com/acme/gif@5.4.2')
        expect(gif['properties']).to eq([{ 'name' => 'getstream:vendored', 'value' => 'true' }])
      end

      it 'fails when Swift cannot read the package' do
        allow(Open3).to receive(:capture3).and_return(['', 'no Package.swift', instance_double(Process::Status, success?: false)])

        expect { generate }.to raise_error(FastlaneCore::Interface::FastlaneError, /no Package.swift/)
      end
    end
  end
end
