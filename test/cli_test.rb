# frozen_string_literal: true

require_relative "test_helper"
require "stringio"
require "open3"
require "shellwords"

class CLITest < Minitest::Test
  def setup
    @root = Dir.mktmpdir("crap4ruby-cli")
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def write(path, content)
    target = File.join(@root, path)
    FileUtils.mkdir_p(File.dirname(target))
    File.write(target, content)
    target
  end

  def run_cli(*arguments)
    @out = StringIO.new
    @err = StringIO.new
    Crap4Ruby::CLI.new(stdout: @out, stderr: @err).run(["--root", @root, *arguments])
  end

  def snapshot
    File.read(File.join(@root, ".metrics/crap.edn"))
  end

  def test_writes_complexity_only_table_and_snapshot
    write("lib/sample.rb", "class Sample\n def pick(x)\n x ? 1 : 0\n end\nend\n")

    assert_equal 0, run_cli("--no-coverage")
    assert_includes @out.string, "CRAP Report"
    assert_includes @out.string, "Scanned 1 file, 1 method."
    assert_includes @out.string, "Coverage disabled"
    assert_includes @out.string, "lib/sample.rb:2"
    assert_match(%r{pick\s+Sample\s+2\s+N/A\s+N/A}, @out.string)
    assert_includes snapshot, ':name "pick"'
    assert_includes snapshot, ":coverage nil, :crap nil"
  end

  def test_complexity_only_ranks_by_complexity_and_uses_the_start_of_define_method
    write("lib/sample.rb", <<~RUBY)
      def apple = 1
      define_method(
        :zebra
      ) do |value|
        value ? 1 : 0
      end
    RUBY

    assert_equal 0, run_cli("--no-coverage")
    assert_match(%r{zebra[^\n]*lib/sample\.rb:2.*apple[^\n]*lib/sample\.rb:1}m, @out.string)
    assert_match(/:name "apple".*:name "zebra"/m, snapshot)
  end

  def test_explains_coverage_exceptions_without_changing_scores
    write("lib/sample.rb", <<~RUBY)
      def inline = 1
      def unmeasured
        1
      end
      methods = [def trailing
        1; end]
      def uncovered
        1
      end
    RUBY
    write("lib/absent.rb", "def absent\n  1\nend\n")
    write("results.json", JSON.generate("Test" => {"coverage" => {
      "lib/sample.rb" => [1, 1, nil, nil, 1, 1, 1, 0, nil]
    }}))

    assert_equal 0, run_cli("--coverage", "results.json", "--verbose")
    assert_includes @out.string, "Scanned 2 files, 5 methods."
    assert_includes @out.string, "Coverage: results.json"
    assert_includes @out.string, "0 above CRAP 30, 3 unknown."
    assert_match(%r{^inline\s+Object\s+1\s+N/A \(body shares declaration line\)\s+N/A}, @out.string)
    assert_match(%r{^trailing\s+Object\s+1\s+N/A \(trailing code shares body line\)\s+N/A}, @out.string)
    assert_match(%r{^unmeasured\s+Object\s+1\s+N/A \(no measurable lines in report\)\s+N/A}, @out.string)
    assert_match(/^absent\s+Object\s+1\s+0\.0% \(file absent from report\)\s+2\.0/, @out.string)
    assert_match(/^uncovered\s+Object\s+1\s+0\.0%\s+2\.0/, @out.string)
  end

  def test_reads_coverage_and_compares_unrounded_scores
    write("lib/sample.rb", "class Sample\n def pick(x)\n x ||= 1\n x\n end\nend\n")
    write("results.json", JSON.generate("RSpec" => {"coverage" => {
      "lib/sample.rb" => {"lines" => [1, 1, 1, 0, nil, nil]}
    }}))

    assert_equal 0, run_cli("--coverage", "results.json", "--use-existing-coverage", "--threshold", "2.5")
    assert_includes @out.string, "No methods exceed CRAP 2.5.\n"
    assert_includes @out.string, "0 above CRAP 2.5, 0 unknown."
    assert_includes snapshot, ":coverage 50.0, :crap 2.5"
    assert_equal 2, run_cli("--coverage", "results.json", "--threshold", "2.49")
    assert_match(/pick\s+Sample\s+2\s+50.0%\s+2.5/, @out.string)
    assert_match(/threshold/i, @err.string)
  end

  def test_filters_terminal_output_without_filtering_the_snapshot_or_enforcing_a_default_threshold
    write("lib/sample.rb", <<~RUBY)
      def high(x)
        x ||= 1
        x ||= 2
        x ||= 3
        x ||= 4
        x ||= 5
      end
      def low(x)
        x ? 1 : 0
      end
      def unknown = 1
    RUBY
    write("results.json", JSON.generate("Test" => {"coverage" => {
      "lib/sample.rb" => [1, 0, 0, 0, 0, 0, nil, 1, 0, nil, 1]
    }}))

    assert_equal 0, run_cli("--coverage", "results.json")
    assert_match(/high\s+Object\s+6\s+0.0%\s+42.0/, @out.string)
    assert_match(/^unknown\s/, @out.string)
    refute_includes @out.string, "low"
    assert_includes snapshot, ':name "low"'
    full_snapshot = snapshot

    assert_equal 2, run_cli("--coverage", "results.json", "--threshold", "5")
    assert_includes @out.string, "low"
    assert_equal full_snapshot, snapshot
    assert_equal 0, run_cli("--coverage", "results.json", "--verbose")
    assert_includes @out.string, "low"
    assert_equal full_snapshot, snapshot
    assert_equal 2, run_cli("--coverage", "results.json", "--verbose", "--no-save", "--threshold", "30")
    assert_includes @out.string, "low"
    assert_equal full_snapshot, snapshot
  end

  def test_no_save_reports_complexity_without_creating_metrics_directory
    write("lib/sample.rb", "def pick(x) = x ? 1 : 0\n")

    assert_equal 0, run_cli("--no-coverage", "--no-save")
    assert_match(%r{pick\s+Object\s+2\s+N/A\s+N/A}, @out.string)
    assert_empty @err.string
    refute_path_exists File.join(@root, ".metrics")
  end

  def test_no_save_preserves_snapshot_when_threshold_is_uncertain
    write("lib/sample.rb", "def pick(x) = x ? 1 : 0\n")
    write(".metrics/crap.edn", "previous snapshot\n")

    assert_equal 1, run_cli("--no-coverage", "--no-save", "--threshold", "5")
    assert_includes @out.string, "pick"
    assert_includes @err.string, "Cannot verify CRAP threshold"
    refute_includes @err.string, "Wrote"
    assert_equal "previous snapshot\n", snapshot
  end

  def test_no_save_reports_coverage_and_measured_threshold_violations
    write("lib/sample.rb", "def pick(x)\n x ? 1 : 0\nend\n")
    write("results.json", JSON.generate("Test" => {"coverage" => {
      "lib/sample.rb" => [1, 0, nil]
    }}))
    write(".metrics/crap.edn", "previous snapshot\n")

    assert_equal 2, run_cli("--coverage", "results.json", "--no-save", "--threshold", "5")
    assert_match(/pick\s+Object\s+2\s+0\.0%\s+6\.0/, @out.string)
    assert_includes @err.string, "CRAP threshold exceeded"
    refute_includes @err.string, "Wrote"
    assert_equal "previous snapshot\n", snapshot
  end

  def test_no_save_does_not_create_snapshot_for_empty_selection
    assert_equal 0, run_cli("--no-save")
    assert_includes @out.string, "No methods found.\n"
    assert_includes @out.string, "Scanned 0 files, 0 methods."
    assert_includes @out.string, "Coverage not read: no source files."
    refute_path_exists File.join(@root, ".metrics")
  end

  def test_preserves_decimal_threshold_precision
    write("lib/sample.rb", "def pick(x)\n value = 1\n if x\n value + 1\n else\n value - 1\n value - 2\n end\nend\n")
    write("results.json", JSON.generate("RSpec" => {"coverage" => {
      "lib/sample.rb" => {"lines" => [1, 1, 1, 1, nil, 0, 0, nil, nil]}
    }}))

    assert_equal 2, run_cli("--coverage", "results.json", "--threshold", "2.25599999999999999999")
    assert_includes @out.string, "1 above CRAP 2.25599999999999999999, 0 unknown."
    assert_equal 0, run_cli("--coverage", "results.json", "--threshold", "2.256")
    assert_equal 0, run_cli("--coverage", "results.json", "--threshold", "0x3")
  end

  def test_requires_unknown_scores_to_fit_the_threshold_at_zero_coverage
    write("lib/sample.rb", "def pick(x) = x ? 1 : 0\n")

    assert_equal 1, run_cli("--no-coverage", "--threshold", "5.99999999999999999999")
    assert_includes @err.string, "Cannot verify CRAP threshold"
    assert_includes @err.string, "Object#pick"
    assert_includes @err.string, "maximum 6"
    refute_includes @err.string, "threshold 6.0"
    assert_includes snapshot, ":coverage nil, :crap nil"
    assert_equal 0, run_cli("--no-coverage", "--threshold", "6")
    refute_includes @err.string, "Cannot verify"
    assert_includes snapshot, ":coverage nil, :crap nil"
  end

  def test_prioritizes_measured_violations_over_unknown_scores
    write("lib/sample.rb", "def measured(x)\n x ? 1 : 0\nend\ndef unknown(x) = x ? 1 : 0\n")
    write("results.json", JSON.generate("RSpec" => {"coverage" => {
      "lib/sample.rb" => {"lines" => [1, 0, nil, 1]}
    }}))

    assert_equal 2, run_cli("--coverage", "results.json", "--threshold", "5")
    assert_includes snapshot, ":coverage 0.0, :crap 6.0"
    assert_includes snapshot, ":coverage nil, :crap nil"
    assert_includes @err.string, "CRAP threshold exceeded"
    refute_includes @err.string, "Cannot verify"
  end

  def test_rejects_unrepresentable_method_names_without_replacing_snapshot
    write("lib/sample.rb", <<~'RUBY')
      # encoding: ASCII-8BIT
      define_method("\xFF") { true }
    RUBY
    write(".metrics/crap.edn", "previous snapshot")

    assert_equal 1, run_cli("--no-coverage")
    assert_includes @err.string, "sample.rb:2: define_method name must be representable in UTF-8"
    assert_equal "previous snapshot", snapshot
  end

  def test_escapes_control_characters_in_literal_method_names
    write("lib/sample.rb", 'define_method("line\nname") { true }')

    assert_equal 1, run_cli("--no-coverage", "--threshold", "1")
    assert_match(%r{^"line\\nname"[^\n]+lib/sample\.rb:1$}, @out.string)
    assert_equal 2, @err.string.lines.size
    assert_includes @err.string, '"Object#line\nname"'
    assert_includes snapshot, ':name "line\nname"'
  end

  def test_rejects_negative_thresholds_that_underflow_float_precision
    write(".metrics/crap.edn", "previous snapshot")

    _, warnings = capture_io do
      assert_equal 1, run_cli("--threshold", "-1e-1000")
    end

    assert_empty(warnings.lines.reject { |line| line.include?("warning: Float -1e-1000 out of range") })
    assert_includes @err.string, "threshold must be finite and nonnegative"
    assert_equal "previous snapshot", snapshot
  end

  def test_discovers_source_and_prunes_tests_hidden_and_generated_trees
    write("app/good.rb", "def good = 1")
    %w[test/example.rb spec/example.rb features/example.rb vendor/example.rb node_modules/example.rb
      target/example.rb coverage/example.rb tmp/example.rb .hidden/example.rb app/item_test.rb
      app/item_spec.rb app/test_item.rb].each { |path| write(path, "def excluded = 1") }

    assert_equal 0, run_cli("--no-coverage")
    assert_includes snapshot, '"good"'
    refute_includes snapshot, '"excluded"'
    assert_equal 0, run_cli("--no-coverage", "test/example.rb")
    assert_includes snapshot, '"excluded"'
    refute_includes snapshot, '"good"'
  end

  def test_combines_source_roots_paths_and_fragment_filters_without_duplicates
    write("app/orders.rb", "def orders = 1")
    write("app/items.rb", "def items = 1")
    write("lib/orders.rb", "def library_orders = 1")

    assert_equal 0, run_cli("--no-coverage", "--source-root", "app", "--source-root", "lib", "orders")
    assert_includes snapshot, '"orders"'
    assert_includes snapshot, '"library_orders"'
    refute_includes snapshot, '"items"'
    assert_equal 0, run_cli("--no-coverage", "app", "app/orders.rb", "orders")
    assert_equal 1, snapshot.scan(':name "orders"').size
    refute_includes snapshot, '"library_orders"'
  end

  def test_errors_preserve_previous_snapshot
    original = "previous snapshot\n"
    write(".metrics/crap.edn", original)
    write("lib/sample.rb", "def good = 1")

    assert_equal 1, run_cli
    assert_includes @err.string, "--no-coverage"
    assert_equal original, snapshot
    write("lib/sample.rb", "def broken(")

    assert_equal 1, run_cli("--no-coverage")
    assert_includes @err.string, "sample.rb:"
    assert_equal original, snapshot
  end

  def test_help_version_invalid_options_and_empty_selection
    assert_equal 0, run_cli("--help")
    assert_includes @out.string, "--coverage-command"
    assert_includes @out.string, "--verbose"
    refute_path_exists File.join(@root, ".metrics")
    assert_equal 0, run_cli("--version")
    assert_includes @out.string, Crap4Ruby::VERSION
    assert_equal 0, run_cli("-v")
    assert_equal "#{Crap4Ruby::VERSION}\n", @out.string
    [["--unknown"], ["--threshold", "-1"], ["--threshold", "NaN"],
      ["--no-coverage", "--coverage-command", "true"], ["--source-root", "missing"]].each do |arguments|
      assert_equal 1, run_cli(*arguments), arguments.inspect
    end
    assert_equal 0, run_cli
    assert_equal "{:entries []}\n", snapshot
  end

  def test_worker_option_preserves_reports_and_rejects_invalid_counts
    write("lib/sample.rb", "def pick(x) = x ? 1 : 0\n")

    assert_equal 0, run_cli("--no-coverage", "--jobs", "1")
    serial_table = @out.string
    serial_snapshot = snapshot

    assert_equal 0, run_cli("--no-coverage", "--jobs", "2")
    assert_equal serial_table, @out.string
    assert_equal serial_snapshot, snapshot
    %w[0 -1 1.5 invalid].each do |value|
      assert_equal 1, run_cli("--jobs", value)
      assert_empty @out.string
      assert_includes @err.string, "jobs"
      assert_equal serial_snapshot, snapshot
    end
    assert_equal 0, run_cli("--help")
    assert_includes @out.string, "--jobs"
  end

  def test_coverage_command_must_succeed_and_refresh_its_report
    write("lib/sample.rb", "def work\n 1\nend\n")
    write("collect.rb", <<~RUBY)
      require "json"
      puts "test output"
      File.write("result.json", JSON.generate("Test" => {"coverage" => {"lib/sample.rb" => [1, 1, nil]}}))
    RUBY
    command = "#{Shellwords.escape(RbConfig.ruby)} collect.rb"

    assert_equal 0, run_cli("--coverage", "result.json", "--coverage-command", command)
    assert_includes @err.string, "test output"
    refute_includes @out.string, "test output"
    assert_includes snapshot, ":coverage 100.0, :crap 1.0"
    original = snapshot

    assert_equal 1, run_cli("--coverage", "result.json", "--coverage-command", "true")
    assert_match(/refresh/, @err.string)
    assert_equal original, snapshot
    assert_equal 1, run_cli("--coverage", "result.json", "--coverage-command", "exit 7")
    assert_match(/7/, @err.string)
    assert_equal original, snapshot
  end

  def test_changed_files_include_staged_unstaged_untracked_and_renamed_paths
    git("init", "-q")
    write("lib/unchanged.rb", "def unchanged = 1")
    write("lib/edited.rb", "def before_edit = 1")
    write("lib/old name.rb", "def renamed = 1")
    write("lib/deleted.rb", "def deleted = 1")
    git("add", "lib")
    git("-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-qm", "fixture")
    write("lib/edited.rb", "def edited = 1")
    git("mv", "lib/old name.rb", "lib/new name.rb")
    git("rm", "-q", "lib/deleted.rb")
    write("lib/untracked ü.rb", "def untracked = 1")
    write("spec/ignored_spec.rb", "def ignored = 1")

    assert_equal 0, run_cli("--changed", "--no-coverage")
    %w[edited renamed untracked].each { |name| assert_includes snapshot, ":name #{name.to_json}" }
    %w[unchanged deleted ignored].each { |name| refute_includes snapshot, ":name #{name.to_json}" }
    assert_equal 0, run_cli("--root", File.join(@root, "lib"), "--changed", "--no-coverage", "new name.rb")
    assert_includes File.read(File.join(@root, "lib/.metrics/crap.edn")), ':name "renamed"'
  end

  def test_changed_outside_a_repository_fails_without_replacing_snapshot
    write("sample.rb", "def good = 1")
    write(".metrics/crap.edn", "keep")

    assert_equal 1, run_cli("--changed", "--no-coverage")
    assert_includes @err.string, "git:"
    assert_equal "keep", snapshot
  end

  def test_excludes_matching_paths_and_globs
    write("app/models/user.rb", "def user = 1\n")
    write("db/migrate/001_init.rb", "def migrate = 1\n")
    write("app/proto/order.pb.rb", "def proto = 1\n")
    write("db/schema.rb", "def schema = 1\n")

    assert_equal 0, run_cli("--no-coverage", "--no-save", "--exclude", "db/migrate",
      "--exclude", "*.pb.rb", "--exclude", "db/schema.rb")
    assert_includes @out.string, "user"
    refute_includes @out.string, "migrate"
    refute_includes @out.string, "proto"
    refute_includes @out.string, "schema"
    refute_includes @out.string, "above CRAP"
  end

  def test_since_selects_committed_branch_changes_and_working_tree_edits
    git("init", "-q")
    write("lib/base.rb", "def base = 1\n")
    git("add", "lib/base.rb")
    git("-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-qm", "base")
    git("branch", "base-branch")
    write("lib/committed.rb", "def committed = 1\n")
    git("add", "lib/committed.rb")
    git("-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-qm", "branch")
    write("lib/dirty.rb", "def dirty = 1\n")

    assert_equal 0, run_cli("--since", "base-branch", "--no-coverage", "--no-save")
    assert_includes @out.string, "committed"
    assert_includes @out.string, "dirty"
    refute_includes @out.string, "base"

    assert_equal 1, run_cli("--since", "--bad-ref", "--no-coverage", "--no-save")
    assert_includes @err.string, "invalid Git ref"
  end

  def test_min_crap_top_and_output_file_options
    write("lib/sample.rb", <<~RUBY)
      def high(x)
        x ||= 1
        x ||= 2
        x ||= 3
      end
      def mid(x)
        x ||= 1
        x ||= 2
      end
      def low(x)
        x ||= 1
      end
    RUBY
    write("results.json", JSON.generate("Test" => {"coverage" => {
      "lib/sample.rb" => [1, 0, 0, 0, nil, 1, 0, 0, nil, 1, 0, nil]
    }}))
    destination = File.join(@root, "out/report.txt")

    assert_equal 0, run_cli("--coverage", "results.json", "--no-save", "--min-crap", "5", "--top", "1",
      "-o", destination)
    assert_empty @out.string
    report = File.read(destination)

    assert_includes report, "high"
    refute_includes report, "mid"
    assert_includes report, "Showing 1 of 3 methods."

    assert_equal 1, run_cli("--no-coverage", "--top", "0")
    assert_includes @err.string, "--top must be positive"
  end

  def test_warns_on_unmatched_filters_stale_coverage_and_absent_coverage_paths
    sample = write("lib/sample.rb", "def work(x)\n  x ? 1 : 0\nend\n")
    report = write("results.json", JSON.generate("Test" => {"coverage" => {
      "/other/checkout/lib/sample.rb" => [1, 1, nil]
    }}))
    future = File.mtime(report) + 60
    File.utime(future, future, sample)

    assert_equal 0, run_cli("--coverage", "results.json", "--no-save")
    assert_includes @err.string, "newer than results.json; coverage may be stale"
    assert_includes @err.string, "none of the analyzed files matched coverage paths"
    assert_includes @err.string, "/other/checkout/lib/sample.rb"

    assert_equal 0, run_cli("--no-coverage", "--no-save", "lib/typo.rb")
    assert_includes @err.string, "no files matched lib/typo.rb"
  end

  def test_threshold_formats_singleton_locations_and_caps_uncertain_output
    methods = (1..22).map { |index| "  def self.m#{index}(x) = x ? 1 : 0" }.join("\n")
    write("lib/sample.rb", "class Box\n#{methods}\nend\n")

    assert_equal 1, run_cli("--no-coverage", "--no-save", "--threshold", "5")
    assert_includes @err.string, "Box.m1 (lib/sample.rb:2) has unknown coverage (maximum 6)"
    assert_includes @err.string, "2 more uncertain methods omitted"
  end

  def git(*arguments)
    output, error, status = Open3.capture3("git", "-C", @root, *arguments)
    raise "git fixture failed: #{output}#{error}" unless status.success?
  end
end
