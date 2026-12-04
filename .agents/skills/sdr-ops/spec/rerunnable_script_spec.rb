# frozen_string_literal: true

require 'spec_helper'

# The re-runnable script from references/writing-scripts.md, run pass by pass as the user would.
RSpec.describe SdrOps::Batch, '#run' do
  let(:druid) { CocinaHelpers::DRUID }
  let(:dsa) { FakeDsa.new.add(build_dro) }
  let(:rows) { [{ 'druid' => druid, 'dbf' => 'rail.dbf', 'codepage' => '936' }] }

  def run_pass(execute:)
    context = build_context(dsa:, execute:, reason: 'Add code page file')
    SdrOps::Batch.new(context).run(rows) do |row, sdr|
      druid = row.fetch('druid')
      cpg = row.fetch('dbf').sub(/\.dbf\z/, '.cpg')
      state = sdr.state(druid, refresh: true)
      next sdr.stage(druid, 'waiting', for: 'accessioning') if state.accessioning

      if state.cocina.structural.contains.flat_map { it.structural.contains }.any? { it.filename == cpg }
        waiting = sdr.workflows.pending(druid, %w[accessionWF preservationIngestWF])
        next sdr.stage(druid, 'waiting', version: state.version, for: waiting) if waiting.any?

        next sdr.stage(druid, 'done', version: state.version)
      end

      sdr.versions.open(druid, description: 'Add code page file') do
        sdr.files.add(druid, filename: cpg, content: row.fetch('codepage'), like: row.fetch('dbf'))
      end
      sdr.stage(druid, 'cpg-added', version: state.version)
    end
  end

  def stages = emitted.select { it.key?('stage') }.map { it.slice('stage', 'version', 'for') }

  it 'runs a re-runnable script one stage per pass, and only reports the item once it is done' do
    run_pass(execute: false)
    expect(stages).to eq [{ 'stage' => 'cpg-added', 'version' => 2 }]
    expect(dsa.calls_for(:update)).to be_empty

    run_pass(execute: true)
    expect(stages).to eq [{ 'stage' => 'cpg-added', 'version' => 2 }]
    expect(dsa.calls_for(:update)).not_to be_empty

    run_pass(execute: true)
    expect(stages).to eq [{ 'stage' => 'waiting', 'for' => 'accessioning' }]

    record = dsa.record(druid)
    record.accessioning = false
    run_pass(execute: true)
    expect(stages).to eq [{ 'stage' => 'waiting', 'version' => 2,
                            'for' => ['accessionWF (workflow not started for this version)',
                                      'preservationIngestWF (workflow not started for this version)'] }]

    %w[accessionWF preservationIngestWF].each do |wf|
      record.workflows[wf] = FakeDsa.workflow_xml(druid, wf, [{ name: 'end', status: 'completed', version: 2 }])
    end
    updates = dsa.calls_for(:update).size
    2.times do
      run_pass(execute: true)
      expect(stages).to eq [{ 'stage' => 'done', 'version' => 2 }]
    end
    expect(dsa.calls_for(:update).size).to eq updates
  end
end
