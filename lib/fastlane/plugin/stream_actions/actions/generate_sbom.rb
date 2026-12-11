require 'json'
require 'open3'
require 'securerandom'
require 'time'

module Fastlane
  module Actions
    class GenerateSbomAction < Action
      def self.run(params)
        version = params[:version]
        package_path = params[:package_path]
        manifest = swift_json(package_path, 'dump-package')
        tree = swift_json(package_path, 'show-dependencies', '--format', 'json')
        revisions = resolved_revisions(File.join(package_path, 'Package.resolved'))

        components = {}
        graph = {}
        used = used_packages(manifest)
        packages = tree['dependencies'].select { |package| used.include?(package['identity'].downcase) }
        missing = used - packages.map { |package| package['identity'].downcase }
        # An SBOM that leaves out a dependency is worse than none.
        UI.user_error!("No resolved package for #{missing.join(', ')}, which the library products use") unless missing.empty?

        direct = packages.map { |package| collect(package, revisions, components, graph) }
        vendored = vendored_components(params[:vendored_dependencies_path], components, graph)

        root = purl("https://github.com/#{params[:github_repo]}", version)
        bom = {
          'bomFormat' => 'CycloneDX',
          'specVersion' => '1.6',
          'serialNumber' => "urn:uuid:#{SecureRandom.uuid}",
          'version' => 1,
          'metadata' => {
            'timestamp' => Time.now.utc.iso8601,
            'component' => {
              'type' => 'library', 'bom-ref' => root, 'name' => params[:github_repo].split('/').last, 'version' => version, 'purl' => root
            }
          },
          'components' => components.values,
          'dependencies' => [{ 'ref' => root, 'dependsOn' => direct + vendored }] +
                            graph.map { |ref, children| { 'ref' => ref, 'dependsOn' => children } }
        }

        output = File.expand_path(params[:output] || "#{params[:github_repo].split('/').last}-#{version}.cdx.json")
        File.write(output, "#{JSON.pretty_generate(bom)}\n")
        UI.success("SBOM with #{components.size} components: #{output}")
        output
      end

      def self.swift_json(package_path, *arguments)
        command = ['swift', 'package', '--package-path', package_path, *arguments]
        stdout, stderr, status = Open3.capture3(*command)
        UI.user_error!("#{command.join(' ')} failed:\n#{stderr}") unless status.success?
        JSON.parse(stdout)
      end

      # A package pinned to a commit or a branch has no version, so its commit stands in for it.
      def self.resolved_revisions(path)
        return {} unless File.exist?(path)

        JSON.parse(File.read(path)).fetch('pins') { [] }.map { |pin| [pin['identity'], pin.dig('state', 'revision')] }.to_h
      end

      # The identities of the packages that the targets of the library products use, directly or through other targets.
      def self.used_packages(manifest)
        targets = manifest['targets'].map { |target| [target['name'], target] }.to_h
        identities = package_identities(manifest)
        pending = manifest['products'].select { |product| product['type'].key?('library') }.flat_map { |product| product['targets'] }
        seen = []
        used = []
        until pending.empty?
          name = pending.shift
          next if seen.include?(name) || !targets[name]

          seen << name
          targets[name]['dependencies'].each do |dependency|
            product, package = dependency['product']
            target = (dependency['byName'] || dependency['target'] || []).first
            if targets.key?(target)
              pending << target
            else
              # A bare name that is not a target is the product of the package with the same name.
              reference = (package || product || target).downcase
              used << identities.fetch(reference) { reference }
            end
          end
        end
        used.uniq
      end

      # `.package(name:url:)` gives a package a name other than its identity, and targets refer to it by that name.
      def self.package_identities(manifest)
        manifest.fetch('dependencies') { [] }.each_with_object({}) do |declaration, identities|
          package = declaration.values.flatten.first
          name = package['nameForTargetDependencyResolutionOnly']
          identities[name.downcase] = package['identity'].downcase if name
        end
      end

      def self.collect(package, revisions, components, graph)
        known = package['version'].to_s
        version = known.empty? || known == 'unspecified' ? revisions.fetch(package['identity']) { 'unspecified' } : known
        ref = purl(package['url'], version)
        unless components.key?(ref)
          components[ref] = {
            'type' => 'library', 'bom-ref' => ref, 'name' => package['identity'], 'version' => version, 'purl' => ref,
            'externalReferences' => [{ 'type' => 'vcs', 'url' => package['url'] }]
          }
          graph[ref] = package['dependencies'].map { |child| collect(child, revisions, components, graph) }
        end
        ref
      end

      # Libraries copied into the repository ship as part of the SDK's own code.
      def self.vendored_components(path, components, graph)
        return [] unless path && File.exist?(path)

        JSON.parse(File.read(path)).map do |library, info|
          ref = "#{info['purl']}@#{info['version']}"
          components[ref] = {
            'type' => 'library', 'bom-ref' => ref, 'name' => library, 'version' => info['version'], 'purl' => ref,
            'properties' => [{ 'name' => 'getstream:vendored', 'value' => 'true' }]
          }
          graph[ref] = []
          ref
        end
      end

      def self.purl(url, version)
        "pkg:swift/#{url.sub(%r{\Ahttps?://}, '').sub(/\.git\z/, '')}@#{version}"
      end

      #####################################################
      # @!group Documentation
      #####################################################

      def self.description
        'Writes a CycloneDX SBOM of what a Swift package ships: the packages its library products depend on, and its vendored libraries'
      end

      def self.available_options
        [
          FastlaneCore::ConfigItem.new(
            key: :version,
            description: 'Version of the SDK the SBOM describes'
          ),
          FastlaneCore::ConfigItem.new(
            env_name: 'GITHUB_REPOSITORY',
            key: :github_repo,
            description: 'GitHub repository of the SDK, such as GetStream/stream-chat-swift'
          ),
          FastlaneCore::ConfigItem.new(
            key: :package_path,
            description: 'Directory of the Package.swift',
            default_value: '.'
          ),
          FastlaneCore::ConfigItem.new(
            key: :vendored_dependencies_path,
            description: 'JSON of libraries copied into the repository: { "<name>": { "version": "...", "purl": "pkg:swift/..." } }. Skipped when missing',
            default_value: 'Scripts/vendored-dependencies.json'
          ),
          FastlaneCore::ConfigItem.new(
            key: :output,
            description: 'Where to write the SBOM. Default: <repository name>-<version>.cdx.json',
            optional: true
          )
        ]
      end

      def self.return_value
        'Absolute path of the SBOM'
      end

      def self.is_supported?(platform)
        true
      end
    end
  end
end
