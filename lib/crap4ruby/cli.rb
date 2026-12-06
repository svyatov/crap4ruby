# frozen_string_literal: true

require "optparse"

module Crap4Ruby
  # Coordinates file discovery, coverage, scoring, and CLI output.
  class CLI
    # Options used exclusively when comparing two JSON reports.
    COMPARISON_FLAGS = %i[base_report head_report enforce limit min_increase].freeze
    COMPARISON_OPTIONS = (COMPARISON_FLAGS + %i[source_roots excludes compare output]).freeze
    UNCERTAIN_LIMIT = 20
    private_constant :UNCERTAIN_LIMIT

    # Sets output destinations without running an analysis.
    #
    # @param stdout [#puts, #write] destination for reports, help, and version output
    # @param stderr [#puts, #write] destination for diagnostics and coverage command output
    def initialize(stdout: $stdout, stderr: $stderr)
      @stdout = stdout
      @stderr = stderr
    end

    # Runs the requested analysis and replaces the snapshot unless --no-save or --json-report is set.
    # Help and version requests produce output without writing a snapshot.
    # Expected usage, input, filesystem, and command errors are printed to stderr.
    #
    # @param arguments [Array<String>] command-line tokens; option parsing mutates this array
    # @return [Integer] 0 on success, 1 on error or an uncertain threshold, 2 on a measured violation
    # @example Analyze complexity without coverage
    #   CLI.new.run(["--no-coverage", "--source-root", "lib"])
    def run(arguments)
      options, parser, paths = parse_options(arguments)
      return @stdout.puts(parser) || 0 if options[:help]
      return @stdout.puts(VERSION) || 0 if options[:version]

      options[:compare] ? compare(options, paths) : analyze(options, paths)
    rescue Error, OptionParser::ParseError, SystemCallError => error
      @stderr.puts("crap4ruby: #{error.message}")
      1
    end

    private

    def analyze(options, paths)
      validate_scan_options(options, paths)
      root = resolve_root(options)
      scope = BaselineReport.scope(root, options[:source_roots]) if options[:json_report]
      files = select_files(root, scope, paths, options)
      coverage, coverage_source = load_coverage(options, root, files.empty?)
      warn_stale_coverage(files, coverage_source, !options[:command].nil?, root)
      entries = Report.sorted(Batch.call(files, coverage, jobs: options[:jobs]))
      warn_absent_coverage(entries, coverage, root)
      output = analysis_output(entries, root, files.size, coverage_source, scope, options)
      @stderr.puts("Wrote #{Report.write(entries, root: root)}") unless options[:no_save] || scope
      deliver_output(output, options[:output])
      threshold_status(entries, options[:threshold], root)
    end

    def resolve_root(options)
      root = File.realpath(options.fetch(:root, Dir.pwd))
      raise Error, "#{root}: project root must be a directory" unless File.directory?(root)

      root
    end

    def select_files(root, scope, paths, options)
      source_roots = scope&.map { |path| File.join(root, path) } || options[:source_roots]
      files = Discovery.call(root: root, source_roots: source_roots, paths: paths,
        changed: options[:changed] == true, since: options[:since], excludes: options[:excludes])
      BaselineReport.validate_files!(root, files) if scope
      warn_unmatched_filters(root, paths, files)
      files
    end

    def deliver_output(output, destination)
      destination ? Report.write_atomic(File.expand_path(destination), output) : @stdout.write(output)
    end

    def analysis_output(entries, root, files, coverage_source, scope, options)
      if scope
        path = options.fetch(:coverage, "coverage/.resultset.json") if coverage_source.is_a?(String)
        return BaselineReport.dump(entries, root: root, source_roots: scope, coverage_path: path,
          revision: options.fetch(:revision))
      end

      display_limit = options[:min_crap] || options[:threshold] || 30
      label = options[:min_crap] ? options[:min_crap_label] : options[:threshold_label]
      Report.terminal(entries, root: root, files: files, coverage_source: coverage_source,
        threshold: display_limit, limit: label, verbose: options[:verbose] == true, top: options[:top])
    end

    # Removes parsed options from arguments and returns the remaining path selectors.
    #
    # @param arguments [Array<String>] mutable command-line tokens
    # @return [Array(Hash, OptionParser, Array<String>)] options, parser, and remaining selectors
    # @raise [OptionParser::ParseError] if an option or threshold is invalid
    def parse_options(arguments)
      # @type var options: options
      options = {source_roots: [], excludes: []}
      parser = OptionParser.new do |cli|
        cli.banner = "Usage: crap4ruby [options] [file-or-directory-or-filter ...]"
        cli.separator "Default output: CRAP > 30 and unknown scores; --threshold or --min-crap sets the display limit."
        add_selection_options(cli, options)
        add_coverage_options(cli, options)
        add_output_options(cli, options)
        add_comparison_options(cli, options)
        add_general_options(cli, options)
      end
      [options, parser, parser.parse(arguments)]
    end

    def add_selection_options(cli, options)
      cli.separator ""
      cli.separator "Selection:"
      cli.on("--root PATH", "Project root (default: current directory)") do |path|
        # @type var path: String
        options[:root] = path
      end
      cli.on("--source-root PATH", "Analyze this directory; repeat for multiple roots") do |path|
        # @type var path: String
        options[:source_roots] << path
      end
      cli.on("--exclude PATTERN", "Exclude matching relative path or glob; repeat for multiple") do |pattern|
        # @type var pattern: String
        options[:excludes] << pattern
      end
      cli.on("--changed", "Analyze Git additions and edits, including untracked files") { options[:changed] = true }
      cli.on("--since REF", "Analyze Git changes since REF (REF...HEAD plus working tree)") do |ref|
        # @type var ref: String
        options[:since] = ref
      end
    end

    def add_coverage_options(cli, options)
      cli.separator ""
      cli.separator "Coverage:"
      cli.on("--coverage PATH", "SimpleCov resultset (default: coverage/.resultset.json)") do |path|
        # @type var path: String
        options[:coverage] = path
      end
      cli.on("--no-coverage", "Complexity only; coverage and CRAP are N/A") { options[:no_coverage] = true }
      cli.on("--use-existing-coverage", "Read reports without running tests (the default)") do
        options[:existing] = true
      end
      cli.on("--coverage-command COMMAND", "Run a shell command that refreshes the resultset") do |command|
        # @type var command: String
        options[:command] = command
      end
    end

    def add_output_options(cli, options)
      cli.separator ""
      cli.separator "Output and thresholds:"
      cli.on("--threshold NUMBER", "Exit 2 above limit; exit 1 if unknown scores could exceed it") do |value|
        # @type var value: String
        options[:threshold] = nonnegative_number(value, "--threshold")
        options[:threshold_label] = value.strip
      end
      cli.on("--min-crap NUMBER", "Display methods above NUMBER without enforcing an exit code") do |value|
        # @type var value: String
        options[:min_crap] = nonnegative_number(value, "--min-crap")
        options[:min_crap_label] = value.strip
      end
      cli.on("--top N", Integer, "Show at most N methods in the terminal table") do |count|
        # @type var count: Integer
        options[:top] = positive_integer(count, "--top")
      end
      cli.on("--verbose", "Show all analyzed methods") { options[:verbose] = true }
      cli.on("--no-save", "Print results without writing .metrics/crap.edn") { options[:no_save] = true }
      cli.on("-o", "--output PATH", "Atomically write output to PATH instead of stdout") do |path|
        # @type var path: String
        options[:output] = path
      end
      cli.on("--jobs N", Integer, "Worker processes (default: automatic; 1 disables workers)") do |jobs|
        # @type var jobs: Integer
        options[:jobs] = positive_integer(jobs, "jobs")
      end
    end

    def add_comparison_options(cli, options)
      cli.separator ""
      cli.separator "Baseline export and comparison:"
      cli.on("--json-report", "Export a complete versioned JSON report (read-only)") { options[:json_report] = true }
      cli.on("--revision SHA", "Full commit ID for --json-report") do |value|
        # @type var value: String
        options[:revision] = value
      end
      cli.on("--compare", "Compare --base-report and --head-report as Markdown") { options[:compare] = true }
      cli.on("--base-report PATH", "JSON report for the base revision") do |value|
        # @type var value: String
        options[:base_report] = value
      end
      cli.on("--head-report PATH", "JSON report for the head revision") do |value|
        # @type var value: String
        options[:head_report] = value
      end
      cli.on("--fail-on-regression", "Enforce the comparison verdict") { options[:enforce] = true }
      cli.on("--limit NUMBER", "CRAP limit for --compare (default: 30)") do |value|
        # @type var value: String
        options[:limit] = nonnegative_number(value, "--limit")
      end
      cli.on("--min-increase NUMBER", "Minimum material increase for --compare (default: 1)") do |value|
        # @type var value: String
        options[:min_increase] = nonnegative_number(value, "--min-increase")
      end
    end

    def add_general_options(cli, options)
      cli.separator ""
      cli.separator "General:"
      cli.on("-h", "--help", "Show help") { options[:help] = true }
      cli.on("-v", "--version", "Show version") { options[:version] = true }
    end

    def positive_integer(value, flag)
      raise OptionParser::InvalidArgument, "#{flag} must be positive" if value < 1

      value
    end

    def nonnegative_number(value, flag)
      number = Float(value)
      raise ArgumentError unless number.finite?

      exact = Rational(value, exception: false) || number.to_r
      raise ArgumentError if exact.negative?

      exact
    rescue ArgumentError
      raise OptionParser::InvalidArgument, "#{flag} must be finite and nonnegative"
    end

    def compare(options, paths)
      validate_compare_options(options, paths)
      base = BaselineReport.load(options.fetch(:base_report))
      head = BaselineReport.load(options.fetch(:head_report))
      BaselineReport.check_compatible!(base, head)
      result = BaselineComparison.call(base, head, limit: options.fetch(:limit, Rational(30)),
        min_increase: options.fetch(:min_increase, Rational(1)))
      enforced = options[:enforce] == true
      deliver_output(BaselineComparison.markdown(result, enforced: enforced), options[:output])
      enforced ? result.status : 0
    end

    def validate_compare_options(options, paths)
      if !paths.empty? || !options[:source_roots].empty? || !options[:excludes].empty? ||
         !(options.keys - COMPARISON_OPTIONS).empty?
        raise Error, "--compare cannot be combined with scan options"
      end
      return if options[:base_report] && options[:head_report]

      raise Error, "--compare requires --base-report and --head-report"
    end

    def validate_scan_options(options, paths)
      raise Error, "comparison options require --compare" if COMPARISON_FLAGS.any? { |flag| options.key?(flag) }

      validate_export(options, paths) if options[:json_report] || options[:revision]
      validate_options(options)
    end

    def validate_export(options, paths)
      raise Error, "--revision requires --json-report" unless options[:json_report]
      raise Error, "--json-report requires --revision SHA" unless options[:revision]
      return unless partial_scope?(options, paths)

      raise Error, "--json-report requires coverage and a complete source scope"
    end

    def partial_scope?(options, paths)
      options[:changed] == true || !options[:since].nil? || options[:no_coverage] == true ||
        !options[:excludes].empty? || !paths.empty?
    end

    # Rejects a coverage command when coverage is disabled or explicitly read-only.
    #
    # @param options [Hash] parsed CLI options
    # @return [void]
    # @raise [Error] if coverage options conflict
    def validate_options(options)
      return unless options[:command] && (options[:no_coverage] || options[:existing])

      raise Error, "--coverage-command cannot be combined with --no-coverage or --use-existing-coverage"
    end

    def warn_unmatched_filters(root, paths, files)
      Discovery.unmatched_filters(root, paths, files).each do |filter|
        @stderr.puts("crap4ruby: warning: no files matched #{Report.label(filter)}")
      end
    end

    def warn_stale_coverage(files, coverage_source, command_ran, root)
      return if command_ran || !coverage_source.is_a?(String) || files.empty?

      report_mtime = File.mtime(coverage_source)
      stale = files.count { |path| File.mtime(path) > report_mtime }
      return if stale.zero?

      report_label = Report.label(Report.relative_path(coverage_source, root))
      noun = stale == 1 ? "file is" : "files are"
      @stderr.puts("crap4ruby: warning: #{stale} analyzed #{noun} newer than #{report_label}; coverage may be stale")
    end

    def warn_absent_coverage(entries, coverage, root)
      return unless coverage && !entries.empty?
      return unless entries.all? { |entry| entry.coverage_note == :absent_file }

      sample = coverage.sample_path
      return unless sample

      @stderr.puts("crap4ruby: warning: none of the analyzed files matched coverage paths " \
                   "(root #{Report.label(root)}, report sample #{Report.label(sample)})")
    end

    # Checks measured scores and bounds unknown scores at zero coverage.
    #
    # @param entries [Array<Entry>] scored methods
    # @param threshold [Rational, nil] maximum allowed score, or nil to disable the check
    # @param root [String] analysis root for displayed locations
    # @return [Integer] 2 for a measured violation, 1 if uncertain, otherwise 0
    def threshold_status(entries, threshold, root)
      return 0 unless threshold

      if entries.any? { |entry| entry.crap && entry.crap > threshold }
        @stderr.puts("CRAP threshold exceeded")
        return 2
      end

      uncertain = entries.select { |entry| !entry.crap && entry.complexity * (entry.complexity + 1) > threshold }
      report_uncertain(uncertain, root)
      uncertain.empty? ? 0 : 1
    end

    def report_uncertain(uncertain, root)
      root_prefix = File.join(root.b, "")
      uncertain.take(UNCERTAIN_LIMIT).each do |entry|
        location = Report.label("#{Report.relative_path(entry.path, root, root_prefix)}:#{entry.line}")
        @stderr.puts("Cannot verify CRAP threshold: #{Report.label(Report.method_label(entry))} " \
                     "(#{location}) has unknown coverage (maximum #{entry.complexity * (entry.complexity + 1)})")
      end
      return unless uncertain.size > UNCERTAIN_LIMIT

      @stderr.puts("Cannot verify CRAP threshold: #{uncertain.size - UNCERTAIN_LIMIT} more uncertain methods omitted")
    end

    def load_coverage(options, root, empty)
      return [nil, false] if options[:no_coverage]
      return [nil, nil] if empty

      report = File.expand_path(options.fetch(:coverage, "coverage/.resultset.json"), root)
      run_coverage(options[:command], root, report) if options[:command]
      [Coverage.load(report, root: root), report]
    end

    # Runs a shell command at root and forwards its combined output to stderr.
    # Requires success and a changed report stamp before coverage can be consumed.
    #
    # @param command [String] command passed to `sh -c` with the caller's environment
    # @param root [String] command working directory
    # @param report [String] expected coverage report path
    # @return [void]
    # @raise [Error] if the command is empty, fails, or leaves the report stamp unchanged
    # @raise [SystemCallError] if the command cannot start or report metadata cannot be read
    def run_coverage(command, root, report)
      require "open3"
      raise Error, "--coverage-command must not be empty" if command.strip.empty?

      before = report_stamp(report)
      status = Open3.popen2e("sh", "-c", command, chdir: root) do |input, output, process|
        input.close
        output.each_line { |line| @stderr.write(line) }
        process.value
      end
      unless status.success?
        raise Error,
          "coverage command failed (exit #{status.exitstatus || "signal #{status.termsig}"})"
      end
      raise Error, "coverage command did not refresh #{report}" if report_stamp(report) == before
    end

    # Captures metadata used to detect a newly generated or refreshed report.
    #
    # @param path [String] coverage report path
    # @return [Array(Integer, Time, Time, Integer), nil] inode, modification time,
    #   change time, and size; nil if the path does not exist
    def report_stamp(path)
      stat = File.stat(path)
      [stat.ino, stat.mtime, stat.ctime, stat.size]
    rescue Errno::ENOENT
      nil
    end
  end
end
