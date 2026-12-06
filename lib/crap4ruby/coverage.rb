# frozen_string_literal: true

require "json"

module Crap4Ruby
  # Merges SimpleCov line coverage across named test suites.
  class Coverage
    # Reads a SimpleCov resultset, accepting legacy arrays and line-coverage objects.
    #
    # @param path [String] JSON resultset path, relative to the working directory or absolute
    # @param root [String] base directory for source paths inside the report
    # @return [Coverage] merged coverage
    # @raise [Error] if the report cannot be read, parsed, or validated
    def self.load(path, root:)
      new(JSON.parse(File.read(path)), root: root)
    rescue SystemCallError => error
      raise Error,
        "#{path}: cannot read coverage report; generate SimpleCov coverage or use --no-coverage (#{error.message})"
    rescue JSON::ParserError, Error => error
      raise Error, "#{path}: invalid SimpleCov report (#{error.message})"
    end

    # Validates and merges suite reports by the maximum hit count for each line.
    #
    # @param suites [Hash{String => Hash}] parsed resultset keyed by suite name
    # @param root [String] base directory for relative source paths
    # @raise [Error] if suites or line coverage are malformed
    def initialize(suites, root:)
      raise Error, "expected named test suites" unless suites.is_a?(Hash) && !suites.empty?

      @files = {}
      @resolved = {}
      suites.each_value { |suite| add_suite(suite, root) }
    end

    # Returns one normalized source path from the coverage report, or nil if empty.
    #
    # @return [String, nil] sample tracked file path
    def sample_path
      @files.each_key.first
    end

    # Measures executable body lines with positive hit counts.
    # Null and out-of-range lines do not enter the denominator.
    #
    # @param method [MethodInfo] method whose path and body lines select coverage
    # @return [Array(Rational, Symbol), Array(Rational, nil), Array(nil, Symbol)] fraction and coverage note
    def measure(method)
      body = method.lines
      return [nil, method.coverage_note] unless body

      lines = lookup_lines(method.path)
      return [Rational(0), :absent_file] unless lines

      covered, total = count_hits(body, lines)
      return [nil, :no_measurable_lines] if total.zero?

      [Rational(covered, total), nil]
    end

    private

    def lookup_lines(path)
      @files.fetch(path) { @files[resolve_path(path)] }
    end

    def resolve_path(path)
      @resolved.fetch(path) do
        expanded = File.expand_path(path)
        @resolved[path] = File.exist?(expanded) ? File.realpath(expanded) : expanded
      end
    end

    def count_hits(body, lines)
      covered = 0
      total = 0
      body.each do |line|
        hit = lines[line - 1]
        next unless hit

        total += 1
        covered += 1 if hit.positive?
      end
      [covered, total]
    end

    def add_suite(suite, root)
      raise Error, "expected a coverage object for each suite" unless suite.is_a?(Hash) && suite["coverage"].is_a?(Hash)

      suite["coverage"].each { |path, data| add_file(path, data, root) }
    end

    # Normalizes a source path and merges line counts across suites.
    #
    # @param path [String] source path from a suite report
    # @param data [Array<Integer, nil>, Hash] legacy counts or an object with a `lines` array
    # @param root [String] base directory for relative source paths
    # @return [void]
    # @raise [Error] if line counts are invalid
    def add_file(path, data, root)
      key = canonical_path(path, root)
      lines = validate_lines(path, data)
      # @type var previous: Array[Integer?]?
      previous = @files[key]
      return @files[key] = lines.dup unless previous

      merge_lines(previous, lines)
    end

    def canonical_path(path, root)
      expanded = File.expand_path(path, root)
      File.exist?(expanded) ? File.realpath(expanded) : expanded
    end

    def validate_lines(path, data)
      lines = data.is_a?(Hash) ? data["lines"] : data
      unless lines.is_a?(Array) && lines.all? { |hit| hit.nil? || (hit.is_a?(Integer) && hit >= 0) }
        raise Error, "#{path}: expected nonnegative line counts or null"
      end

      # Every element was validated above; Steep cannot narrow an array through all?.
      lines #: Array[Integer?]
    end

    def merge_lines(previous, lines)
      lines.each_with_index do |hit, index|
        next unless hit

        current = previous[index]
        previous[index] = hit if current.nil? || hit > current
      end
    end
  end
end
