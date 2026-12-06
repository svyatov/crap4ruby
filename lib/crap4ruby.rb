# frozen_string_literal: true

require_relative "crap4ruby/version"

# Static method analysis, coverage, and CRAP reporting for the CLI.
# These Ruby interfaces are maintainer APIs, outside the compatibility policy.
#
# @api private
module Crap4Ruby
  # Invalid source, coverage, command options, or external command results.
  class Error < StandardError
  end

  # Immutable static analysis of one method definition.
  MethodInfo = Data.define(:name, :namespace, :complexity, :lines, :path, :line, :coverage_note, :singleton)

  # Immutable analysis result with coverage and a CRAP score.
  Entry = Data.define(:name, :namespace, :complexity, :coverage, :crap, :path, :line, :coverage_note, :singleton)

  root = File.dirname(__FILE__)
  autoload :Analyzer, File.expand_path("crap4ruby/analyzer", root)
  autoload :Coverage, File.expand_path("crap4ruby/coverage", root)
  autoload :Score, File.expand_path("crap4ruby/score", root)
  autoload :Batch, File.expand_path("crap4ruby/batch", root)
  autoload :Report, File.expand_path("crap4ruby/report", root)
  autoload :Discovery, File.expand_path("crap4ruby/discovery", root)
  autoload :BaselineEntry, File.expand_path("crap4ruby/baseline_report", root)
  autoload :BaselineReport, File.expand_path("crap4ruby/baseline_report", root)
  autoload :BaselineComparison, File.expand_path("crap4ruby/baseline_comparison", root)
  autoload :BaselineMarkdown, File.expand_path("crap4ruby/baseline_markdown", root)
  autoload :CLI, File.expand_path("crap4ruby/cli", root)

  # @!parse
  #   class Crap4Ruby::MethodInfo
  #     # @return [String] method name, prefixed with `self.` for singleton methods
  #     attr_reader :name
  #     # @return [String] lexical owner, or `Object` for a top-level method
  #     attr_reader :namespace
  #     # @return [Integer] cyclomatic complexity of the body
  #     attr_reader :complexity
  #     # @return [Array<Integer>, nil] one-based body lines, or nil when disabled or ambiguous
  #     attr_reader :lines
  #     # @return [String] source path supplied to the analyzer
  #     attr_reader :path
  #     # @return [Integer] one-based declaration line
  #     attr_reader :line
  #     # @return [Symbol, nil] reason the analyzer could not attribute body lines
  #     attr_reader :coverage_note
  #     # @return [Boolean] whether the method is a singleton method
  #     attr_reader :singleton
  #   end
  #   class Crap4Ruby::Entry
  #     # @return [String] method name, prefixed with `self.` for singleton methods
  #     attr_reader :name
  #     # @return [String] lexical owner, or `Object` for a top-level method
  #     attr_reader :namespace
  #     # @return [Integer] cyclomatic complexity
  #     attr_reader :complexity
  #     # @return [Float, nil] percentage from 0 to 100, or nil when unmeasurable or disabled
  #     attr_reader :coverage
  #     # @return [Rational, Float, nil] CRAP score, or nil when coverage is unknown
  #     attr_reader :crap
  #     # @return [String] source path supplied to the analyzer
  #     attr_reader :path
  #     # @return [Integer] one-based declaration line
  #     attr_reader :line
  #     # @return [Symbol, nil] reason for an exceptional coverage result
  #     attr_reader :coverage_note
  #     # @return [Boolean] whether the method is a singleton method
  #     attr_reader :singleton
  #   end
end
