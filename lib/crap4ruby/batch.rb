# frozen_string_literal: true

require "etc"

module Crap4Ruby
  # Analyzes selected files and scores their methods in input order.
  module Batch
    # Carries a worker error alongside its original input index so serial error order is preserved.
    WorkerFailure = Data.define(:index, :error)
    private_constant :WorkerFailure

    # @!parse
    #   class Crap4Ruby::Batch::WorkerFailure
    #     # @return [Integer] zero-based input index of the file that raised the error
    #     attr_reader :index
    #     # @return [StandardError] exception raised while analyzing that file
    #     attr_reader :error
    #   end

    # Reads Ruby source without executing it and preserves method order per file.
    #
    # @param files [Array<String>] source paths in analysis order
    # @param coverage [Coverage, nil] measured coverage, or nil for complexity only
    # @param jobs [Integer, nil] worker count, or nil for automatic selection
    # @return [Array<Entry>] scored methods in file and traversal order
    # @raise [ArgumentError] if the requested worker count is not positive
    def self.call(files, coverage, jobs: nil)
      raise ArgumentError, "jobs must be positive" if jobs && jobs < 1

      count = worker_count(files.size, jobs)
      count > 1 ? parallel(files, coverage, count) : serial(files, coverage)
    end

    class << self
      private

      def worker_count(size, jobs)
        return 1 if size < 2 || jobs == 1 || (!jobs && size < 64)
        return 1 unless Process.respond_to?(:fork) && Thread.list.one?

        [size, jobs || [4, Etc.nprocessors].min].min
      end

      def serial(files, coverage)
        analyzer = Analyzer.new(coverage: !coverage.nil?)
        files.flat_map do |path|
          analyzer.call(File.binread(path), path: path).map { |method| Score.call(method, coverage) }
        end
      end

      def parallel(files, coverage, count)
        # @type var workers: Array[worker]
        workers = [] #: Array[worker]
        begin
          stripe(files, count).each do |chunk|
            Thread.handle_interrupt(Exception => :never) { start_worker(chunk, coverage, workers) }
          end
        rescue NotImplementedError, Errno::EAGAIN, Errno::ENOMEM, Errno::EMFILE, Errno::ENFILE
          cleanup(workers)
          return serial(files, coverage)
        end
        drain(workers)
        results = workers.map { |worker| receive(worker) }
        assemble(results, files.size)
      ensure
        cleanup(workers)
      end

      def stripe(files, count)
        # @type var buckets: Array[Array[[Integer, String]]]
        buckets = Array.new(count) { [] }
        files.each_with_index { |path, index| buckets.fetch(index % count) << [index, path] }
        buckets
      end

      def start_worker(files, coverage, workers)
        # @type var pipes: Array[IO]
        pipes = []
        pid = nil #: Integer?
        begin
          2.times { pipes.concat(IO.pipe) }
          pid = Process.fork do
            run_child(pipes, files, coverage, workers)
          end
          workers << [pipes.fetch(0), pid, pipes.fetch(3), +"".b]
        ensure
          close_pipe(pipes[1])
          close_pipe(pipes[2])
          unless pid
            close_pipe(pipes[0])
            close_pipe(pipes[3])
          end
        end
      end

      def run_child(pipes, files, coverage, workers)
        # @type var status: Integer
        status = 1
        workers.each do |worker|
          close_pipe(worker[0])
          close_pipe(worker[2])
        end
        close_pipe(pipes.fetch(0))
        close_pipe(pipes.fetch(3))
        cancellation = pipes.fetch(2)
        Thread.new do
          cancellation.read
          Process.exit!(1)
        end
        result = child_result(files, coverage)
        Marshal.dump(result, pipes.fetch(1))
        status = 0
      ensure
        begin
          close_pipe(pipes[1])
        ensure
          Process.exit!(status)
        end
      end

      def child_result(files, coverage)
        analyzer = Analyzer.new(coverage: !coverage.nil?)
        files.map do |index, path|
          [index, analyze_file(analyzer, path, coverage)]
        rescue StandardError => error
          return WorkerFailure.new(index, error)
        end
      end

      def analyze_file(analyzer, path, coverage)
        analyzer.call(File.binread(path), path: path).map { |method| Score.call(method, coverage) }
      end

      def drain(workers)
        pending = workers.to_h { |worker| [worker[0], worker[3]] }
        until pending.empty?
          ready, = IO.select(pending.keys)
          ready&.each { |reader| read_chunk(reader, pending) }
        end
      end

      def read_chunk(reader, pending)
        pending.fetch(reader) << reader.readpartial(65_536)
      rescue EOFError
        pending.delete(reader)
      end

      def receive(worker)
        # @type var reader: IO
        reader = worker[0]
        data = worker[3]
        data << reader.read.to_s unless reader.closed?
        status = reap(worker)
        if status && !status.success?
          raise Error,
            "analysis worker failed (exit #{status.exitstatus || "signal #{status.termsig}"})"
        end

        validate_payload(decode(data))
      rescue EOFError, TypeError, ArgumentError => error
        raise Error, "analysis worker returned an invalid payload: #{error.message}"
      ensure
        close_pipe(reader)
      end

      def validate_payload(payload)
        return payload if payload.is_a?(WorkerFailure) && payload.error.is_a?(StandardError)
        raise Error, "analysis worker returned invalid results" unless valid_chunk?(payload)

        payload #: Array[file_entries]
      end

      def valid_chunk?(payload)
        return false unless payload.is_a?(Array)

        items = payload #: Array[Object]
        items.all? { |pair| valid_pair?(pair) }
      end

      def valid_pair?(pair)
        return false unless pair.is_a?(Array) && pair.size == 2

        tuple = pair #: Array[Object]
        entries = tuple[1]
        tuple[0].is_a?(Integer) && entries.is_a?(Array) && entries.all?(Entry)
      end

      def assemble(results, file_count)
        failures = [] #: Array[WorkerFailure]
        # @type var ordered: Array[Array[Entry]?]
        ordered = Array.new(file_count)
        results.each do |chunk|
          if chunk.is_a?(WorkerFailure)
            failures << chunk
          else
            chunk.each { |index, entries| ordered[index] = entries }
          end
        end
        failure = failures.min_by(&:index)
        raise failure.error if failure

        ordered.compact.flat_map { |entries| entries }
      end

      def decode(data)
        # Only this call's child processes supply Marshal data; receive validates its shape.
        # rubocop:disable-next Security/MarshalLoad
        Marshal.load(data)
      end

      def cleanup(workers)
        Thread.handle_interrupt(Exception => :never) do
          workers.each do |worker|
            close_pipe(worker[2])
            close_pipe(worker[0])
          end
          # Close every cancellation channel before waiting for any worker.
          # rubocop:disable-next Style/CombinableLoops
          workers.each { |worker| reap(worker) }
        end
      end

      def reap(worker)
        pid = worker[1]
        return unless pid

        Thread.handle_interrupt(Exception => :never) do
          # @type var status: Process::Status?
          begin
            _, status = Process.wait2(pid)
          rescue Errno::ECHILD
            # A host's SIGCHLD handler may have consumed the exit status.
            status = nil
          end
          worker[1] = nil
          status
        end
      end

      def close_pipe(pipe)
        pipe.close if pipe && !pipe.closed?
      end
    end
  end
end
