# frozen_string_literal: true

# ─── Coverage (must start before loading main.rb) ─────────────────────────────
unless defined?(Coverage) && Coverage.running?
  require 'coverage'
  Coverage.start
end

# ─── Dependencies ─────────────────────────────────────────────────────────────
require 'rspec'
require 'rspec/core/formatters/base_formatter'
require 'open3'
require 'fileutils'
require 'tmpdir'

MAIN_RB      = File.expand_path('../main.rb', __dir__)
PROJECT_ROOT = File.dirname(MAIN_RB)

require MAIN_RB

# ─── Custom Formatter ─────────────────────────────────────────────────────────
class ReadableFormatter < RSpec::Core::Formatters::BaseFormatter
  RSpec::Core::Formatters.register(
    self,
    :example_group_started,
    :example_group_finished,
    :example_passed,
    :example_failed,
    :example_pending,
    :dump_summary
  )

  PASS  = "\e[32;1m[ PASS ]\e[0m"
  FAIL  = "\e[31;1m[ FAIL ]\e[0m"
  ERROR = "\e[31;1m[ERROR ]\e[0m"
  SKIP  = "\e[33;1m[ SKIP ]\e[0m"

  DIVIDER     = "\e[90m#{'─' * 72}\e[0m"
  DIVIDER_FAT = "\e[90m#{'═' * 72}\e[0m"

  def initialize(output)
    super
    @depth    = 0
    @failures = []
    @counts   = { passed: 0, failed: 0, pending: 0 }
  end

  # Top-level describe groups cycle through distinct colors
  GROUP_COLORS = [
    "\e[34;1m",  # bold blue
    "\e[35;1m",  # bold magenta
    "\e[36;1m",  # bold cyan
    "\e[33;1m",  # bold yellow
  ].freeze

  def example_group_started(notification)
    group = notification.group
    if group.parent_groups.size <= 1
      output.puts if @depth.zero?
      color = GROUP_COLORS[@depth % GROUP_COLORS.size]
      output.puts "  #{color}#{group.description}\e[0m"
    else
      output.puts "    #{'  ' * (@depth - 1)}\e[90m▸ \e[0m\e[37m#{group.description}\e[0m"
    end
    @depth += 1
  end

  def example_group_finished(_notification)
    @depth -= 1 if @depth > 0
  end

  def example_passed(notification)
    @counts[:passed] += 1
    print_example(PASS, notification.example)
  end

  def example_failed(notification)
    @counts[:failed] += 1
    ex    = notification.example
    exc   = ex.execution_result.exception
    badge = exc.is_a?(RSpec::Expectations::ExpectationNotMetError) ? FAIL : ERROR
    print_example(badge, ex)
    @failures << notification
  end

  def example_pending(notification)
    @counts[:pending] += 1
    ex = notification.example
    output.puts "    #{'  ' * [0, @depth - 1].max}#{SKIP}  #{ex.description}"
  end

  def dump_summary(notification)
    output.puts
    output.puts DIVIDER_FAT

    unless @failures.empty?
      output.puts "\n  \e[1;31mFailures:\e[0m\n"
      @failures.each_with_index do |n, i|
        ex  = n.example
        exc = ex.execution_result.exception
        output.puts "  \e[1m#{i + 1}) #{ex.full_description}\e[0m"
        exc.message.lines.first(6).each do |line|
          output.puts "     \e[31m#{line.rstrip}\e[0m"
        end
        output.puts "     \e[90m# #{ex.location}\e[0m"
        output.puts
      end
      output.puts DIVIDER
    end

    t   = notification.examples.size
    p   = @counts[:passed]
    f   = @counts[:failed]
    s   = @counts[:pending]
    sec = format('%.3fs', notification.duration)

    parts = ["\e[32m#{p} passed\e[0m"]
    parts << "\e[31m#{f} failed\e[0m"  if f > 0
    parts << "\e[33m#{s} pending\e[0m" if s > 0

    overall = f.zero? ? "\e[32;1m✔  All #{t} tests passed\e[0m" : "\e[31;1m✖  #{f} of #{t} tests failed\e[0m"
    output.puts "\n  #{overall}"
    output.puts "  #{parts.join('  |  ')}  \e[90m(#{sec})\e[0m"
    output.puts DIVIDER_FAT
  end

  private

  def print_example(badge, example)
    indent = '  ' * [0, @depth - 1].max
    time   = format('%.3fs', example.execution_result.run_time)
    output.puts "    #{indent}#{badge}  #{example.description}  \e[90m(#{time})\e[0m"
  end
end

# ─── Helpers ──────────────────────────────────────────────────────────────────

ONE_MB = 2**20

# Create a sparse file of the given byte size (no real data written).
def make_file(path, bytes)
  File.open(path, 'wb') { |f| f.truncate(bytes) }
  path
end

# Run main.rb in a subprocess with given ENV hash.
# Unset keys by passing nil as value.
def run_main(env = {})
  clean_env = {
    'AC_ANALYZER_SOURCE_PATH'        => nil,
    'AC_ANALYZER_FILESIZE_THRESHOLD' => nil,
    'AC_ANALYZER_FILESIZE_ACTION'    => nil,
    'AC_APK_PATH'                    => nil,
    'AC_AAB_PATH'                    => nil,
    'AC_EXPORT_DIR'                  => nil
  }.merge(env)
  # Keep nil values: Open3.capture3 treats a nil value as "unset this variable
  # in the child", which is what isolates the missing-variable tests from the
  # ambient environment.
  Open3.capture3(clean_env, "ruby #{MAIN_RB}")
end

# ─── Tests ────────────────────────────────────────────────────────────────────

RSpec.describe '#get_env_variable' do
  around do |example|
    old = ENV['_TEST_VAR']
    example.run
    ENV['_TEST_VAR'] = old
  end

  it 'returns the value when the key is set' do
    ENV['_TEST_VAR'] = 'hello'
    expect(get_env_variable('_TEST_VAR')).to eq('hello')
  end

  it 'returns nil when the key is missing' do
    ENV.delete('_TEST_VAR')
    expect(get_env_variable('_TEST_VAR')).to be_nil
  end

  it 'returns nil when the value is an empty string' do
    ENV['_TEST_VAR'] = ''
    expect(get_env_variable('_TEST_VAR')).to be_nil
  end
end

# ─────────────────────────────────────────────────────────────────────────────

RSpec.describe '#file_size' do
  let(:tmpdir) { Dir.mktmpdir('filesize_test') }
  after { FileUtils.rm_rf(tmpdir) }

  it 'returns the size in MB formatted with two decimals' do
    path = make_file(File.join(tmpdir, 'app.apk'), 3 * ONE_MB + ONE_MB / 2)
    expect(file_size(path)).to eq('3.50')
  end

  it "returns '0.00' for an empty file" do
    path = make_file(File.join(tmpdir, 'empty.apk'), 0)
    expect(file_size(path)).to eq('0.00')
  end

  it 'raises ArgumentError with context when path is nil' do
    expect { file_size(nil) }.to raise_error(ArgumentError, /file_size: path is nil or empty/)
  end

  it 'raises ArgumentError with context when path is empty' do
    expect { file_size('') }.to raise_error(ArgumentError, /file_size: path is nil or empty/)
  end

  it 'raises Errno::ENOENT when the file does not exist' do
    expect { file_size(File.join(tmpdir, 'missing.apk')) }.to raise_error(Errno::ENOENT)
  end
end

# ─────────────────────────────────────────────────────────────────────────────

RSpec.describe '#check_file_size' do
  let(:tmpdir) { Dir.mktmpdir('check_test') }
  let(:path)   { make_file(File.join(tmpdir, 'app.ipa'), 5 * ONE_MB) }

  before { allow($stdout).to receive(:puts) }
  after  { FileUtils.rm_rf(tmpdir) }

  it 'does nothing when the file is under the threshold' do
    expect { check_file_size(path, 10.0, 'fail') }.not_to raise_error
    expect($stdout).not_to have_received(:puts).with(/bigger than/)
  end

  it "warns but does not raise when over the threshold with action 'warn'" do
    expect { check_file_size(path, 1.0, 'warn') }.not_to raise_error
    expect($stdout).to have_received(:puts).with(/File size: 5.0 is bigger than thresold: 1.0 MB/)
  end

  it "raises 'Failing the workflow' when over the threshold with action 'fail'" do
    expect { check_file_size(path, 1.0, 'fail') }.to raise_error(RuntimeError, 'Failing the workflow')
  end

  it 'skips the check when threshold is 0' do
    expect { check_file_size(path, 0, 'fail') }.not_to raise_error
    expect($stdout).not_to have_received(:puts).with(/bigger than/)
  end

  it 'returns silently when path is nil' do
    expect(check_file_size(nil, 1.0, 'fail')).to be_nil
    expect($stdout).not_to have_received(:puts)
  end

  it 'returns silently when path is empty' do
    expect(check_file_size('', 1.0, 'fail')).to be_nil
    expect($stdout).not_to have_received(:puts)
  end

  it 'returns silently when the file does not exist' do
    expect(check_file_size(File.join(tmpdir, 'missing.ipa'), 1.0, 'fail')).to be_nil
    expect($stdout).not_to have_received(:puts)
  end
end

# ─────────────────────────────────────────────────────────────────────────────

RSpec.describe '#ipa_path' do
  let(:tmpdir) { Dir.mktmpdir('export_test') }

  around do |example|
    old = ENV['AC_EXPORT_DIR']
    example.run
    ENV['AC_EXPORT_DIR'] = old
  end
  after { FileUtils.rm_rf(tmpdir) }

  it 'returns the .ipa file inside AC_EXPORT_DIR' do
    ipa = make_file(File.join(tmpdir, 'MyApp.ipa'), 0)
    make_file(File.join(tmpdir, 'notes.txt'), 0)
    ENV['AC_EXPORT_DIR'] = tmpdir
    expect(ipa_path).to eq(ipa)
  end

  it 'returns an empty string when no .ipa exists' do
    ENV['AC_EXPORT_DIR'] = tmpdir
    expect(ipa_path).to eq('')
  end

  it 'returns an empty string when AC_EXPORT_DIR points to a missing directory' do
    ENV['AC_EXPORT_DIR'] = File.join(tmpdir, 'does-not-exist')
    expect(ipa_path).to eq('')
  end
end

# ─────────────────────────────────────────────────────────────────────────────

RSpec.describe 'ENV validation' do
  let(:tmpdir) { Dir.mktmpdir('env_val_test') }
  after { FileUtils.rm_rf(tmpdir) }

  # AC_EXPORT_DIR is optional by design: it is only used to locate an IPA for
  # the default-artifact check. Android-only workflows run without it, so a
  # missing or empty value must NOT fail the step.
  context 'AC_EXPORT_DIR is missing' do
    it 'exits 0 and skips the IPA check' do
      out, err, status = run_main
      expect(status.exitstatus).to eq(0), err
      expect(out).to include('Checking default artifacts')
      expect(out).not_to match(/\.ipa/)
    end
  end

  context 'AC_EXPORT_DIR is empty string' do
    it 'exits 0 and skips the IPA check' do
      out, err, status = run_main('AC_EXPORT_DIR' => '')
      expect(status.exitstatus).to eq(0), err
      expect(out).to include('Checking default artifacts')
      expect(out).not_to match(/\.ipa/)
    end
  end

  context 'AC_EXPORT_DIR contains an oversized IPA' do
    before { make_file(File.join(tmpdir, 'MyApp.ipa'), 2 * ONE_MB) }

    it "fails the step with action 'fail'" do
      out, err, status = run_main(
        'AC_EXPORT_DIR'                  => tmpdir,
        'AC_ANALYZER_FILESIZE_THRESHOLD' => '1',
        'AC_ANALYZER_FILESIZE_ACTION'    => 'fail'
      )
      expect(status.exitstatus).not_to eq(0)
      expect(out).to include("Checking #{File.join(tmpdir, 'MyApp.ipa')}")
      expect(err).to include('Failing the workflow')
    end

    it "only warns with action 'warn'" do
      out, err, status = run_main(
        'AC_EXPORT_DIR'                  => tmpdir,
        'AC_ANALYZER_FILESIZE_THRESHOLD' => '1',
        'AC_ANALYZER_FILESIZE_ACTION'    => 'warn'
      )
      expect(status.exitstatus).to eq(0), err
      expect(out).to include('is bigger than thresold: 1.0 MB')
    end
  end

  context 'AC_ANALYZER_SOURCE_PATH is set' do
    it 'checks only the user supplied path' do
      apk = make_file(File.join(tmpdir, 'app.apk'), 0)
      out, err, status = run_main('AC_ANALYZER_SOURCE_PATH' => apk)
      expect(status.exitstatus).to eq(0), err
      expect(out).to include('Checking user supplied path')
      expect(out).to include("Checking #{apk}")
    end
  end
end

# ─── Coverage Report ──────────────────────────────────────────────────────────
def print_coverage_report
  return unless defined?(Coverage) && Coverage.running?

  result = begin
    Coverage.result(stop: false, clear: false)
  rescue ArgumentError
    Coverage.result
  end

  main_path = result.keys.find { |p| p&.end_with?('main.rb') }
  return puts("\nCoverage: main.rb not found in results") unless main_path

  data      = result[main_path]
  lines     = data.each_with_index.reject { |c, _| c.nil? }
  total     = lines.size
  covered   = lines.count { |c, _| c.to_i > 0 }
  pct       = total.positive? ? (covered * 100.0 / total).round(1) : 100.0
  uncovered = lines.select { |c, _| c.to_i == 0 }.map { |_, i| i + 1 }

  color = pct == 100 ? "\e[32;1m" : pct >= 80 ? "\e[33m" : "\e[31m"
  bar_filled = (pct / 5).round
  bar = "\e[32m" + '█' * bar_filled + "\e[90m" + '░' * (20 - bar_filled) + "\e[0m"

  puts "\n\e[90m#{'═' * 72}\e[0m"
  puts '  Coverage Report'
  puts "\e[90m#{'─' * 72}\e[0m"
  puts "  main.rb  #{bar}  #{color}#{pct}%\e[0m  (#{covered}/#{total} lines)"
  if uncovered.any? && uncovered.size <= 20
    puts "  Uncovered lines: \e[90m#{uncovered.join(', ')}\e[0m"
  elsif uncovered.any?
    puts "  Uncovered lines: \e[90m#{uncovered.first(15).join(', ')} … (+#{uncovered.size - 15} more)\e[0m"
  end
  puts "\e[90m#{'═' * 72}\e[0m"
end

# ─── Runner ───────────────────────────────────────────────────────────────────
if __FILE__ == $PROGRAM_NAME
  RSpec.configure do |config|
    config.add_formatter ReadableFormatter
    config.color        = true
    config.order        = :defined
  end

  exit_code = RSpec::Core::Runner.run(['--order', 'defined'])
  print_coverage_report
  exit exit_code
end
