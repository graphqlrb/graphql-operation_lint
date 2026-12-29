# frozen_string_literal: true

require "json"
require "minitest/autorun"
require "open3"
require "stringio"
require "tmpdir"
require "graphql/operation_lint"

class OperationLintCLITest < Minitest::Test
  ROOT = File.expand_path("../..", __dir__)
  EXECUTABLE = File.join(ROOT, "exe/graphql-operation-lint")

  def test_cli_discovers_config_and_renders_two_formats
    with_project do |directory|
      File.write(File.join(directory, ".graphql-operation-lint.yml"), <<~YAML)
        version: 1
        schema:
          sources: [schema.graphql]
        documents:
          include: ['operations/**/*.gql']
      YAML
      stdout, stderr, status = cli(directory, "check", "--format", "json", "--format", "sarif:result.sarif")
      assert_equal 1, status, stderr
      assert_equal ["spec/fields-on-correct-type"], JSON.parse(stdout).fetch("diagnostics").map { |item| item.fetch("rule") }
      sarif = JSON.parse(File.read(File.join(directory, "result.sarif")))
      assert_equal "2.1.0", sarif.fetch("version")
      links = sarif.dig("runs", 0, "tool", "driver", "rules").map { |rule| rule["helpUri"] }
      refute_empty links
      assert links.all? { |link| link.start_with?("https://github.com/graphqlrb/graphql-operation_lint/blob/main/docs/rules.md#") }, links
    end
  end

  def test_every_rule_links_to_a_section_of_the_reference
    reference = File.readlines(File.expand_path("../../docs/rules.md", __dir__), chomp: true)
    sections = reference.grep(/\A\#{2,3} /).map { |line| line.sub(/\A#+ /, "").delete("`").downcase.tr(" ", "-") }
    links = GraphQL::OperationLint::BUILT_INS.values.map { |rule| rule.docs_url[/#(.+)\z/, 1] }
    assert_empty links - sections
  end

  def test_cli_can_check_positions_and_use_same_file_fragment_resolution
    with_project do |directory|
      File.write(File.join(directory, "operations/query.gql"), "query GetName { ...Parts }")
      File.write(File.join(directory, "operations/fragment.gql"), "fragment Parts on Query { name }")
      stdout, stderr, status = cli(directory, "operations/*.gql", "--format", "json")
      assert_equal 0, status, stderr
      assert_equal ["operation/schema-less"], JSON.parse(stdout).fetch("diagnostics").map { |item| item.fetch("rule") }

      File.write(File.join(directory, ".graphql-operation-lint.yml"), <<~YAML)
        version: 1
        documents:
          fragment_resolution: same_file
      YAML
      stdout, stderr, status = cli(directory, "--documents", "operations/*.gql", "--format", "json")
      assert_equal 1, status, stderr
      assert_includes JSON.parse(stdout).fetch("diagnostics").map { |item| item.fetch("rule") }, "spec/known-fragment-names"
    end
  end

  def test_aliases_are_relative_to_the_configuration_file
    with_project do |directory|
      { "ee/bits.gql" => "fragment Bits on Query { name }", "ce/bits.gql" => "fragment Bits on Query { name }",
        "ce/query.gql" => "#import '~/bits.gql'\nquery GetName { ...Bits }" }.each do |path, text|
        FileUtils.mkdir_p(File.join(directory, "app", File.dirname(path)))
        File.write(File.join(directory, "app", path), text)
      end
      File.write(File.join(directory, "app/lint.yml"), <<~YAML)
        version: 1
        extends: []
        documents: { include: ['**/*.gql'], aliases: { "~": ce } }
      YAML
      stdout, stderr, status = cli(directory, "--config", "app/lint.yml", "--format", "json")
      assert_equal 0, status, stdout + stderr
    end
  end

  def test_cli_honors_suppression_and_baseline
    with_project do |directory|
      File.write(File.join(directory, ".graphql-operation-lint.yml"), <<~YAML)
        version: 1
        schema:
          sources: [schema.graphql]
        documents:
          include: ['operations/**/*.gql']
        baseline: baseline.json
      YAML
      _, stderr, status = cli(directory, "baseline", "update")
      assert_equal 0, status, stderr
      stdout, stderr, status = cli(directory, "check", "--format", "json")
      assert_equal 0, status, stderr
      assert_equal 1, JSON.parse(stdout).fetch("summary").fetch("suppressed").fetch("baseline")

      File.write(File.join(directory, "operations/query.gql"), <<~GRAPHQL)
        query GetName {
          # graphql-lint-disable-next-line spec/fields-on-correct-type -- planned change
          missing
        }
      GRAPHQL
      stdout, stderr, status = cli(directory, "check", "--no-baseline", "--format", "json")
      assert_equal 0, status, stderr
      assert_equal 1, JSON.parse(stdout).fetch("summary").fetch("suppressed").fetch("comment")
    end
  end

  def test_invalid_schema_and_invalid_document_have_different_exit_statuses
    with_project do |directory|
      File.write(File.join(directory, "operations/query.gql"), "query Broken {")
      _, stderr, status = cli(directory, "check", "operations/*.gql", "--schema", "schema.graphql")
      assert_equal 1, status, stderr
      File.write(File.join(directory, "schema.graphql"), "type Query {")
      stdout, stderr, status = cli(directory, "check", "operations/*.gql", "--schema", "schema.graphql", "--format", "json")
      assert_equal 2, status, stderr
      assert JSON.parse(stdout).fetch("diagnostics").first.fetch("fatal")
    end
  end

  def test_cli_reads_every_glob_and_schema_of_the_command_line
    with_project do |directory|
      File.write(File.join(directory, "more.graphql"), "extend type Query { extra: String }")
      File.write(File.join(directory, "other.gql"), "query Other { extra missing }")
      File.write(File.join(directory, "third.gql"), "query Third { missing }")
      stdout, stderr, status = cli(directory, "other.gql", "--documents", "third.gql", "--documents", "operations/*.gql",
        "--schema", "schema.graphql", "--schema", "more.graphql", "--format", "json")
      assert_equal 1, status, stderr
      assert_equal %w[operations/query.gql other.gql third.gql].product(["spec/fields-on-correct-type"]),
        JSON.parse(stdout).fetch("diagnostics").map { |item| [item.dig("location", "path"), item.fetch("rule")] }
    end
  end

  def test_cli_writes_the_sdl_of_an_introspection_schema
    with_project do |directory|
      schema = GraphQL::Schema.from_definition("type Query { name: String }")
      File.write(File.join(directory, "schema.json"), schema.to_json)
      _, stderr, status = cli(directory, "operations/*.gql", "--schema", "schema.json", "--emit-generated-sdl", "generated.graphql")
      assert_equal 1, status, stderr
      assert_includes File.read(File.join(directory, "generated.graphql")), "type Query {"
    end
  end

  def test_executable_passes_arguments_and_returns_the_exit_status
    with_project do |directory|
      stdout, stderr, status = Open3.capture3(RbConfig.ruby, "-I", File.join(ROOT, "lib"), EXECUTABLE,
        "operations/*.gql", "--schema", "schema.graphql", "--format", "json", chdir: directory)
      assert_equal 1, status.exitstatus, stderr
      assert_equal ["spec/fields-on-correct-type"], JSON.parse(stdout).fetch("diagnostics").map { |item| item.fetch("rule") }
    end
  end

  private

  def with_project
    Dir.mktmpdir("operation-lint") do |directory|
      Dir.mkdir(File.join(directory, "operations"))
      File.write(File.join(directory, "schema.graphql"), "type Query { name: String }")
      File.write(File.join(directory, "operations/query.gql"), "query GetName { missing }")
      yield directory
    end
  end

  def cli(directory, *args)
    stdout, stderr = StringIO.new, StringIO.new
    status = Dir.chdir(directory) { GraphQL::OperationLint::CLI.run(args, stdout: stdout, stderr: stderr) }
    [stdout.string, stderr.string, status]
  end
end
