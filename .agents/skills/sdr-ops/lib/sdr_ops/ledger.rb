# frozen_string_literal: true

module SdrOps
  # Append-only JSON-lines record of every action in a run (runs/<run>/ledger.jsonl).
  # It also answers "did this run open that version?", which gates content changes.
  class Ledger
    OPENING_ACTIONS = %w[version.open version.adopt object.register].freeze

    attr_reader :path

    def initialize(path:, run_id:, env:, as:)
      @path = path
      @base = { run_id:, env:, as: }
    end

    # @param result [String] ok | planned | skipped | stopped | error
    def record(druid:, action:, result:, dry_run:, args: {}, before: nil, after: nil, message: nil)
      row = { ts: Time.now.utc.iso8601, **@base, druid:, action:, args:, dry_run:, before:, after:, result:, message: }
      FileUtils.mkdir_p(File.dirname(path))
      File.open(path, 'a') do |file|
        file.flock(File::LOCK_EX)
        file.puts(JSON.generate(row.compact))
      end
      row
    end

    # @return [Array<Integer>] versions of this druid that this run opened (for real, not in a dry run).
    # Registering an object counts as opening its version 1, and adopting a version counts as opening it.
    def opened_versions(druid)
      rows.filter_map do |row|
        next unless row['druid'] == druid && OPENING_ACTIONS.include?(row['action']) && row['result'] == 'ok'
        next if row['dry_run'] || row['env'] != @base[:env]

        row.dig('after', 'version')&.to_i
      end
    end

    # This run's real, successful `action` rows for the druid in this environment: what a re-runnable script checks
    # before repeating an action whose effect SDR doesn't show afterwards (e.g. a workflow reset that failed again).
    # `version:` keeps rows for that object version (the one the action left or acted on); other keywords must
    # equal the row's args (e.g. workflow:, step:, status:). Dry-run rows never count.
    def actions(druid, action, version: nil, **args)
      druid = Druid.normalize(druid)
      expected = JSON.parse(JSON.generate(args))
      rows.select do |row|
        row['druid'] == druid && row['action'] == action && row['result'] == 'ok' && !row['dry_run'] &&
          row['env'] == @base[:env] && (version.nil? || row_version(row) == version.to_i) &&
          expected.all? { |key, value| row.dig('args', key) == value }
      end
    end

    def done?(druid, action, **) = actions(druid, action, **).any?

    # Rows are read once and then only what has been appended since, so repeated lookups in a batch stay cheap.
    def rows
      return [] unless File.exist?(path)

      restart if @read_to.nil? || File.size(path) < @read_to
      File.open(path) do |file|
        file.seek(@read_to)
        while (line = file.gets)
          break unless line.end_with?("\n") # a row still being written

          @read_to += line.bytesize
          row = parse(line)
          @cache << row if row
        end
      end
      @cache.dup
    end

    private

    def restart
      @cache = []
      @read_to = 0
    end

    def parse(line)
      JSON.parse(line)
    rescue JSON::ParserError
      nil
    end

    def row_version(row)
      (row.dig('after', 'version') || row.dig('args', 'version') || row.dig('before', 'version'))&.to_i
    end
  end
end
