# frozen_string_literal: true

require "open3"

module Crap4Ruby
  # Selects Ruby source files from explicit paths, directories, and Git changes.
  module Discovery
    # Directory names excluded during recursive traversal.
    EXCLUDED = %w[test tests spec features vendor node_modules target coverage tmp log pkg build dist].freeze
    EXCLUDED_SET = EXCLUDED.to_h { |name| [name, true] }.freeze
    TEST_FILE = /\A(?:test|spec)_|_(?:test|spec)\.rb\z/
    private_constant :EXCLUDED_SET, :TEST_FILE

    # Combines source roots and existing paths, then applies exclusions, filters, and Git selection.
    # Explicit files bypass traversal exclusions but must have the `.rb` extension.
    # Defaults to the project root when no source roots or existing paths are given.
    #
    # @param root [String] absolute project directory
    # @param source_roots [Array<String>] source directories, absolute or relative to root
    # @param paths [Array<String>] existing paths or substring filters relative to root
    # @param changed [Boolean] restrict results to staged, unstaged, and untracked files
    # @param since [String, nil] Git ref to diff against `HEAD` (combined with uncommitted changes)
    # @param excludes [Array<String>] relative path prefixes or glob patterns to exclude
    # @return [Array<String>] sorted, unique real paths; substring filters use OR
    # @raise [Error] if a source root is not a directory, a Git ref is invalid, or Git fails
    # @raise [SystemCallError] if paths cannot be read or resolved
    def self.call(root:, source_roots:, paths:, changed:, since: nil, excludes: [])
      existing, filters = paths.partition { |path| File.exist?(File.expand_path(path, root)) }
      roots = selection_roots(root, source_roots, existing)
      normalized_excludes = normalize_excludes(excludes)
      files =
        if changed || since
          select_git_files(root, roots, changed: changed, since: since, excludes: normalized_excludes)
        else
          discover_files(root, roots, normalized_excludes)
        end
      apply_filters(files, root, filters)
    end

    # Returns non-existent positional selectors that matched no discovered files.
    #
    # @param root [String] absolute project directory
    # @param paths [Array<String>] positional CLI selectors
    # @param files [Array<String>] discovered real paths
    # @return [Array<String>] substring filters with zero matches
    def self.unmatched_filters(root, paths, files)
      filters = paths.reject { |path| File.exist?(File.expand_path(path, root)) }
      return [] if filters.empty?

      prefix = File.join(root, "")
      relative = files.map { |path| path.delete_prefix(prefix) }
      filters.select { |filter| relative.none? { |path| path.include?(filter) } }
    end

    # Validates directory roots and combines them with explicit paths.
    #
    # @param root [String] absolute project directory
    # @param source_roots [Array<String>] explicit source directories
    # @param existing [Array<String>] existing positional paths
    # @return [Array<String>] expanded roots, defaulting to the project directory
    def self.selection_roots(root, source_roots, existing)
      roots = source_roots.map do |path|
        directory = File.expand_path(path, root)
        raise Error, "#{path}: source root must be a directory" unless File.directory?(directory)

        directory
      end
      roots.concat(existing.map { |path| File.expand_path(path, root) })
      roots << root if roots.empty?
      roots
    end

    # Walks a directory without following symlinks or entering excluded directories.
    # Hidden files and test/spec filenames are excluded; extensions are not filtered unless specified.
    #
    # @param root [String] directory to traverse, including an explicitly selected hidden directory
    # @param excludes [Array<String>] normalized relative path prefixes or glob patterns to skip
    # @param prefix_root [String, nil] base path prefix used to evaluate exclusion patterns
    # @param extension [String, nil] required file extension (e.g., `".rb"`), or nil for all files
    # @return [Array<String>] candidate file paths in traversal order
    # @raise [SystemCallError] if traversal fails
    def self.walk(root, excludes: [], prefix_root: nil, extension: nil)
      paths = [] #: Array[String]
      walk_directory(root, prefix_root, excludes, extension, paths)
      paths
    end

    # Runs Git in the project directory without a shell.
    #
    # @param root [String] working directory for Git
    # @param arguments [Array<String>] command and arguments
    # @return [String] standard output, preserving NUL separators
    # @raise [Error] if Git exits unsuccessfully
    # @raise [SystemCallError] if Git cannot be started
    def self.git(root, *arguments)
      output, error, status = Open3.capture3("git", "-C", root, *arguments)
      raise Error, "git: #{error.strip}" unless status.success?

      output
    end

    # Finds existing staged, unstaged, and untracked files under the project directory.
    # Deleted files are omitted and renames are treated as deletion and addition.
    #
    # @param root [String] directory inside a Git working tree
    # @return [Array<String>] real paths, without extension or traversal filtering
    # @raise [Error] if Git cannot inspect the working tree
    # @raise [SystemCallError] if Git cannot start or a path cannot be resolved
    def self.changed_files(root)
      raw_changed_files(root).map { |path| File.realpath(path) }
    end

    class << self
      private

      def discover_files(root, roots, excludes)
        prefix = File.join(root, "")
        files = roots.flat_map do |path|
          if File.file?(path)
            File.extname(path) == ".rb" ? [File.realpath(path)] : []
          else
            walk(File.realpath(path), excludes: excludes, prefix_root: prefix, extension: ".rb")
          end
        end
        files.reject! { |path| excluded_entry?(path, prefix, excludes) } unless excludes.empty?
        files.uniq.sort
      end

      def apply_filters(files, root, filters)
        return files if filters.empty?

        prefix = File.join(root, "")
        files.select do |path|
          relative = path.delete_prefix(prefix)
          filters.any? { |filter| relative.include?(filter) }
        end
      end

      def normalize_excludes(excludes)
        excludes.filter_map do |pattern|
          clean = pattern.delete_prefix("./").delete_suffix("/")
          clean unless clean.empty?
        end
      end

      def walk_directory(directory, prefix_root, excludes, extension, paths)
        Dir.each_child(directory) do |name|
          next if name.start_with?(".")

          walk_entry(File.join(directory, name), name, prefix_root, excludes, extension, paths)
        end
      end

      def walk_entry(path, name, prefix_root, excludes, extension, paths)
        stat = File.lstat(path)
        return if stat.symlink?

        if stat.directory?
          return if EXCLUDED_SET.key?(name) || excluded_entry?(path, prefix_root, excludes)

          walk_directory(path, prefix_root, excludes, extension, paths)
        elsif stat.file?
          return if skip_file?(path, name, prefix_root, excludes, extension)

          paths << path
        end
      end

      def skip_file?(path, name, prefix_root, excludes, extension)
        return true if extension && File.extname(name) != extension

        name.b.match?(TEST_FILE) || excluded_entry?(path, prefix_root, excludes)
      end

      def excluded_entry?(path, prefix_root, excludes)
        return false if excludes.empty? || !prefix_root

        relative = path.delete_prefix(prefix_root)
        basename = File.basename(relative)
        excludes.any? { |pattern| exclude_match?(relative, basename, pattern) }
      end

      def exclude_match?(relative, basename, pattern)
        return true if relative == pattern || relative.start_with?("#{pattern}/")
        return true if File.fnmatch?(pattern, relative, File::FNM_PATHNAME | File::FNM_EXTGLOB)

        !pattern.include?("/") && File.fnmatch?(pattern, basename, File::FNM_EXTGLOB)
      end

      def select_git_files(root, roots, changed:, since:, excludes:)
        explicit_files, dir_roots = roots.partition { |path| File.file?(path) }
        explicit_set = explicit_files.to_h { |path| [File.realpath(path), true] }
        dir_prefixes = dir_roots.map { |path| File.join(File.realpath(path), "") }.uniq
        root_prefix = File.join(File.realpath(root), "")
        git_paths(root, changed: changed, since: since).filter_map do |raw_path|
          select_git_candidate(raw_path, explicit_set, dir_prefixes, root_prefix, excludes)
        end.uniq.sort
      end

      def select_git_candidate(raw_path, explicit_set, dir_prefixes, root_prefix, excludes)
        return unless File.extname(raw_path) == ".rb"

        real = File.realpath(raw_path)
        return if excluded_entry?(real, root_prefix, excludes)
        return real if explicit_set.key?(real)
        return if File.symlink?(raw_path)

        real if dir_prefixes.any? { |prefix| inside_walkable_dir?(real, prefix) }
      end

      def inside_walkable_dir?(path, dir_prefix)
        return false unless path.start_with?(dir_prefix)

        parts = path.delete_prefix(dir_prefix).split("/")
        name = parts.pop.to_s
        return false if name.start_with?(".") || name.b.match?(TEST_FILE)

        parts.none? { |segment| segment.start_with?(".") || EXCLUDED_SET.key?(segment) }
      end

      def git_paths(root, changed:, since:)
        top = git(root, "rev-parse", "--show-toplevel").chomp
        paths = [] #: Array[String]
        paths.concat(raw_since_files(root, top, since)) if since
        paths.concat(raw_changed_files(root, top)) if changed || since
        paths.uniq
      end

      def raw_changed_files(root, top = git(root, "rev-parse", "--show-toplevel").chomp)
        git(root, "status", "--porcelain=v1", "-z", "--no-renames", "--untracked-files=all", "--", ".")
          .split("\0").filter_map do |entry|
            path = File.join(top, entry[3..].to_s)
            path if File.file?(path)
          end
      end

      def raw_since_files(root, top, ref)
        raise Error, "#{ref.dump}: invalid Git ref" if ref.empty? || ref.start_with?("-") || ref.include?("\0")

        git(root, "diff", "--name-only", "-z", "--diff-filter=ACMR", "#{ref}...HEAD", "--", ".")
          .split("\0").filter_map do |entry|
            path = File.join(top, entry)
            path if File.file?(path)
          end
      end
    end
  end
end
