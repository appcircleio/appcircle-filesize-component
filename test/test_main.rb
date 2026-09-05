# frozen_string_literal: true

# ─── Dependencies ─────────────────────────────────────────────────────────────
require 'rspec'
require 'rspec/core/formatters/base_formatter'
require 'open3'
require 'fileutils'
require 'tmpdir'
require 'stringio'
require 'rbconfig'
require 'English'

MAIN_RB      = File.expand_path('../main.rb', __dir__)
PROJECT_ROOT = File.dirname(MAIN_RB)

require_relative '../main.rb'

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

  GROUP_COLORS = [
    "\e[34;1m",  # bold blue
    "\e[35;1m",  # bold magenta
    "\e[36;1m",  # bold cyan
    "\e[33;1m"   # bold yellow
  ].freeze

  def initialize(output)
    super
    @depth    = 0
    @failures = []
    @counts   = { passed: 0, failed: 0, pending: 0 }
  end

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
    @depth -= 1 if @depth.positive?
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
    parts << "\e[31m#{f} failed\e[0m"  if f.positive?
    parts << "\e[33m#{s} pending\e[0m" if s.positive?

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

MB = 2**20

# Create a file of an exact size (sparse, so large sizes stay instant).
def make_file(path, megabytes)
  FileUtils.mkdir_p(File.dirname(path))
  File.open(path, 'wb') { |f| f.truncate((megabytes * MB).round) }
  path
end

# Capture everything the block writes to stdout.
def capture_stdout
  original = $stdout
  $stdout  = StringIO.new
  yield
  $stdout.string
ensure
  $stdout = original
end

# Run main.rb in a subprocess with a clean environment.
# Keys left as nil are unset in the child process.
def run_main(env = {})
  clean_env = {
    'AC_ANALYZER_SOURCE_PATH'        => nil,
    'AC_ANALYZER_FILESIZE_THRESHOLD' => nil,
    'AC_ANALYZER_FILESIZE_ACTION'    => nil,
    'AC_APK_PATH'                    => nil,
    'AC_AAB_PATH'                    => nil,
    'AC_EXPORT_DIR'                  => nil
  }.merge(env)
  Open3.capture3(clean_env, RbConfig.ruby, MAIN_RB)
end

# ─── Tests ────────────────────────────────────────────────────────────────────

RSpec.describe 'Required libraries' do
  %w[English pathname fileutils].each do |lib|
    it "loads '#{lib}'" do
      expect { require lib }.not_to raise_error
    end
  end
end

# ─────────────────────────────────────────────────────────────────────────────

RSpec.describe '#get_env_variable' do
  around do |example|
    old = ENV['_TEST_VAR']
    example.run
    old.nil? ? ENV.delete('_TEST_VAR') : ENV['_TEST_VAR'] = old
  end

  context 'positive paths' do
    it 'returns the value when the key is set' do
      ENV['_TEST_VAR'] = 'hello'
      expect(get_env_variable('_TEST_VAR')).to eq('hello')
    end

    it 'returns a whitespace-only value as-is (only "" counts as empty)' do
      ENV['_TEST_VAR'] = '   '
      expect(get_env_variable('_TEST_VAR')).to eq('   ')
    end

    it 'returns a numeric-looking value as a String' do
      ENV['_TEST_VAR'] = '200'
      expect(get_env_variable('_TEST_VAR')).to eq('200')
    end
  end

  context 'negative paths' do
    it 'returns nil when the key is missing' do
      ENV.delete('_TEST_VAR')
      expect(get_env_variable('_TEST_VAR')).to be_nil
    end

    it 'returns nil when the value is an empty string' do
      ENV['_TEST_VAR'] = ''
      expect(get_env_variable('_TEST_VAR')).to be_nil
    end
  end
end

# ─────────────────────────────────────────────────────────────────────────────

RSpec.describe '#file_size' do
  let(:tmpdir) { Dir.mktmpdir('filesize_unit') }
  after { FileUtils.rm_rf(tmpdir) }

  context 'positive paths' do
    it 'reports a 1 MB file as "1.00"' do
      expect(file_size(make_file(File.join(tmpdir, 'a.apk'), 1))).to eq('1.00')
    end

    it 'reports a 12 MB file as "12.00"' do
      expect(file_size(make_file(File.join(tmpdir, 'b.aab'), 12))).to eq('12.00')
    end

    it 'reports a half-MB file as "0.50"' do
      expect(file_size(make_file(File.join(tmpdir, 'c.ipa'), 0.5))).to eq('0.50')
    end

    it 'reports an empty file as "0.00"' do
      expect(file_size(make_file(File.join(tmpdir, 'empty.apk'), 0))).to eq('0.00')
    end

    it 'rounds to exactly two decimal places' do
      expect(file_size(make_file(File.join(tmpdir, 'odd.apk'), 1.23456))).to eq('1.23')
    end

    it 'returns a String, not a Float' do
      expect(file_size(make_file(File.join(tmpdir, 'type.apk'), 1))).to be_a(String)
    end
  end

  context 'negative paths' do
    it 'raises Errno::ENOENT for a path that does not exist' do
      expect { file_size(File.join(tmpdir, 'nope.apk')) }.to raise_error(Errno::ENOENT)
    end

    it 'raises Errno::ENOENT for an empty path' do
      expect { file_size('') }.to raise_error(Errno::ENOENT)
    end
  end
end

# ─────────────────────────────────────────────────────────────────────────────

RSpec.describe '#check_file_size' do
  let(:tmpdir) { Dir.mktmpdir('checksize_unit') }
  after { FileUtils.rm_rf(tmpdir) }

  context 'when the file is under the threshold' do
    let(:path) { make_file(File.join(tmpdir, 'small.apk'), 1) }

    it 'does not raise with action "fail"' do
      expect { capture_stdout { check_file_size(path, 10, 'fail') } }.not_to raise_error
    end

    it 'does not raise with action "warn"' do
      expect { capture_stdout { check_file_size(path, 10, 'warn') } }.not_to raise_error
    end

    it 'prints which file it is checking' do
      expect(capture_stdout { check_file_size(path, 10, 'warn') }).to include("Checking #{path}")
    end

    it 'does not print a threshold warning' do
      expect(capture_stdout { check_file_size(path, 10, 'warn') }).not_to include('bigger than')
    end
  end

  context 'when the file size equals the threshold' do
    let(:path) { make_file(File.join(tmpdir, 'exact.apk'), 5) }

    it 'does not raise (the comparison is strictly greater-than)' do
      expect { capture_stdout { check_file_size(path, 5, 'fail') } }.not_to raise_error
    end

    it 'does not print a threshold warning' do
      expect(capture_stdout { check_file_size(path, 5, 'fail') }).not_to include('bigger than')
    end
  end

  context 'when the file is over the threshold' do
    let(:path) { make_file(File.join(tmpdir, 'big.apk'), 20) }

    it 'raises "Failing the workflow" with action "fail"' do
      expect { capture_stdout { check_file_size(path, 10, 'fail') } }
        .to raise_error(RuntimeError, /Failing the workflow/)
    end

    it 'only warns with action "warn"' do
      expect { capture_stdout { check_file_size(path, 10, 'warn') } }.not_to raise_error
    end

    it 'prints the actual size and the threshold' do
      output = capture_stdout { check_file_size(path, 10, 'warn') }
      expect(output).to include('20.0')
      expect(output).to include('10')
      expect(output).to include('bigger than')
    end

    it 'does not raise when the action is nil' do
      expect { capture_stdout { check_file_size(path, 10, nil) } }.not_to raise_error
    end

    it 'does not raise for an unknown action' do
      expect { capture_stdout { check_file_size(path, 10, 'explode') } }.not_to raise_error
    end

    it 'is case-sensitive about "fail"' do
      expect { capture_stdout { check_file_size(path, 10, 'FAIL') } }.not_to raise_error
    end
  end

  context 'when the threshold is 0 (check disabled)' do
    let(:path) { make_file(File.join(tmpdir, 'huge.apk'), 500) }

    it 'does not raise even with action "fail"' do
      expect { capture_stdout { check_file_size(path, 0, 'fail') } }.not_to raise_error
    end

    it 'does not print a threshold warning' do
      expect(capture_stdout { check_file_size(path, 0, 'fail') }).not_to include('bigger than')
    end

    it 'still prints which file it is checking' do
      expect(capture_stdout { check_file_size(path, 0, 'fail') }).to include("Checking #{path}")
    end
  end

  context 'when the path does not point to a file (negative paths)' do
    it 'returns nil for a non-existent path' do
      expect(capture_stdout { check_file_size(File.join(tmpdir, 'ghost.apk'), 1, 'fail') }).to eq('')
    end

    it 'does not raise for a non-existent path with action "fail"' do
      expect { capture_stdout { check_file_size(File.join(tmpdir, 'ghost.apk'), 1, 'fail') } }
        .not_to raise_error
    end

    it 'does not raise for a nil path' do
      expect { capture_stdout { check_file_size(nil, 1, 'fail') } }.not_to raise_error
    end

    it 'does not raise for an empty path' do
      expect { capture_stdout { check_file_size('', 1, 'fail') } }.not_to raise_error
    end

    it 'prints nothing for a nil path' do
      expect(capture_stdout { check_file_size(nil, 1, 'fail') }).to eq('')
    end
  end
end

# ─────────────────────────────────────────────────────────────────────────────

RSpec.describe '#ipa_path' do
  let(:tmpdir) { Dir.mktmpdir('ipapath_unit') }

  around do |example|
    old = ENV['AC_EXPORT_DIR']
    example.run
    old.nil? ? ENV.delete('AC_EXPORT_DIR') : ENV['AC_EXPORT_DIR'] = old
  end

  after { FileUtils.rm_rf(tmpdir) }

  context 'positive paths' do
    it 'returns the .ipa found in AC_EXPORT_DIR' do
      ipa = make_file(File.join(tmpdir, 'MyApp.ipa'), 1)
      ENV['AC_EXPORT_DIR'] = tmpdir
      expect(ipa_path).to eq(ipa)
    end

    it 'ignores files that are not .ipa' do
      make_file(File.join(tmpdir, 'MyApp.apk'), 1)
      make_file(File.join(tmpdir, 'exportOptions.plist'), 0)
      ipa = make_file(File.join(tmpdir, 'MyApp.ipa'), 1)
      ENV['AC_EXPORT_DIR'] = tmpdir
      expect(ipa_path).to eq(ipa)
    end

    it 'returns a single .ipa when several exist' do
      make_file(File.join(tmpdir, 'A.ipa'), 1)
      make_file(File.join(tmpdir, 'B.ipa'), 1)
      ENV['AC_EXPORT_DIR'] = tmpdir
      expect(ipa_path).to end_with('.ipa')
    end

    it 'reads AC_EXPORT_DIR at call time' do
      ENV['AC_EXPORT_DIR'] = tmpdir
      expect(ipa_path).to eq('')
      ipa = make_file(File.join(tmpdir, 'Later.ipa'), 1)
      expect(ipa_path).to eq(ipa)
    end
  end

  context 'negative paths' do
    it 'returns an empty String when the export dir holds no .ipa' do
      make_file(File.join(tmpdir, 'MyApp.aab'), 1)
      ENV['AC_EXPORT_DIR'] = tmpdir
      expect(ipa_path).to eq('')
    end

    it 'returns an empty String when the export dir does not exist' do
      ENV['AC_EXPORT_DIR'] = File.join(tmpdir, 'missing')
      expect(ipa_path).to eq('')
    end

    it 'never returns nil (always a String)' do
      ENV['AC_EXPORT_DIR'] = File.join(tmpdir, 'missing')
      expect(ipa_path).to be_a(String)
    end

    it 'does not raise when AC_EXPORT_DIR is unset' do
      ENV.delete('AC_EXPORT_DIR')
      expect { ipa_path }.not_to raise_error
    end
  end
end

# ─────────────────────────────────────────────────────────────────────────────

RSpec.describe 'main.rb as a script' do
  let(:tmpdir) { Dir.mktmpdir('filesize_script') }
  after { FileUtils.rm_rf(tmpdir) }

  describe 'user supplied path (AC_ANALYZER_SOURCE_PATH set)' do
    it 'announces that it checks the user supplied path' do
      out, _err, status = run_main(
        'AC_ANALYZER_SOURCE_PATH'        => make_file(File.join(tmpdir, 'app.apk'), 1),
        'AC_ANALYZER_FILESIZE_THRESHOLD' => '10',
        'AC_ANALYZER_FILESIZE_ACTION'    => 'warn'
      )
      expect(out).to include('Checking user supplied path')
      expect(out).not_to include('Checking default artifacts')
      expect(status.exitstatus).to eq(0)
    end

    it 'succeeds when the artifact is under the threshold' do
      apk = make_file(File.join(tmpdir, 'small.apk'), 1)
      out, _err, status = run_main(
        'AC_ANALYZER_SOURCE_PATH'        => apk,
        'AC_ANALYZER_FILESIZE_THRESHOLD' => '200',
        'AC_ANALYZER_FILESIZE_ACTION'    => 'fail'
      )
      expect(status.exitstatus).to eq(0)
      expect(out).to include("Checking #{apk}")
      expect(out).not_to include('bigger than')
    end

    it 'fails the workflow when over the threshold and the action is "fail"' do
      _out, err, status = run_main(
        'AC_ANALYZER_SOURCE_PATH'        => make_file(File.join(tmpdir, 'big.apk'), 20),
        'AC_ANALYZER_FILESIZE_THRESHOLD' => '10',
        'AC_ANALYZER_FILESIZE_ACTION'    => 'fail'
      )
      expect(status.exitstatus).not_to eq(0)
      expect(err).to match(/Failing the workflow/)
    end

    it 'only warns when over the threshold and the action is "warn"' do
      out, _err, status = run_main(
        'AC_ANALYZER_SOURCE_PATH'        => make_file(File.join(tmpdir, 'big.apk'), 20),
        'AC_ANALYZER_FILESIZE_THRESHOLD' => '10',
        'AC_ANALYZER_FILESIZE_ACTION'    => 'warn'
      )
      expect(status.exitstatus).to eq(0)
      expect(out).to include('bigger than')
    end

    it 'skips the check when the threshold is 0' do
      out, _err, status = run_main(
        'AC_ANALYZER_SOURCE_PATH'        => make_file(File.join(tmpdir, 'big.apk'), 500),
        'AC_ANALYZER_FILESIZE_THRESHOLD' => '0',
        'AC_ANALYZER_FILESIZE_ACTION'    => 'fail'
      )
      expect(status.exitstatus).to eq(0)
      expect(out).not_to include('bigger than')
    end

    it 'treats a missing threshold as 0 and skips the check' do
      _out, _err, status = run_main(
        'AC_ANALYZER_SOURCE_PATH'     => make_file(File.join(tmpdir, 'big.apk'), 500),
        'AC_ANALYZER_FILESIZE_ACTION' => 'fail'
      )
      expect(status.exitstatus).to eq(0)
    end

    it 'treats a non-numeric threshold as 0 and skips the check' do
      _out, _err, status = run_main(
        'AC_ANALYZER_SOURCE_PATH'        => make_file(File.join(tmpdir, 'big.apk'), 500),
        'AC_ANALYZER_FILESIZE_THRESHOLD' => 'not-a-number',
        'AC_ANALYZER_FILESIZE_ACTION'    => 'fail'
      )
      expect(status.exitstatus).to eq(0)
    end

    it 'accepts a fractional threshold' do
      _out, err, status = run_main(
        'AC_ANALYZER_SOURCE_PATH'        => make_file(File.join(tmpdir, 'big.apk'), 1),
        'AC_ANALYZER_FILESIZE_THRESHOLD' => '0.5',
        'AC_ANALYZER_FILESIZE_ACTION'    => 'fail'
      )
      expect(status.exitstatus).not_to eq(0)
      expect(err).to match(/Failing the workflow/)
    end

    it 'succeeds and checks nothing when the supplied path does not exist' do
      missing = File.join(tmpdir, 'ghost.apk')
      out, _err, status = run_main(
        'AC_ANALYZER_SOURCE_PATH'        => missing,
        'AC_ANALYZER_FILESIZE_THRESHOLD' => '1',
        'AC_ANALYZER_FILESIZE_ACTION'    => 'fail'
      )
      expect(status.exitstatus).to eq(0)
      expect(out).to include('Checking user supplied path')
      expect(out).not_to include("Checking #{missing}")
    end
  end

  describe 'default artifacts (AC_ANALYZER_SOURCE_PATH unset)' do
    it 'announces that it checks the default artifacts' do
      out, _err, status = run_main('AC_ANALYZER_FILESIZE_THRESHOLD' => '10')
      expect(out).to include('Checking default artifacts')
      expect(out).not_to include('Checking user supplied path')
      expect(status.exitstatus).to eq(0)
    end

    it 'falls back to the default artifacts when the source path is an empty string' do
      out, _err, status = run_main(
        'AC_ANALYZER_SOURCE_PATH'        => '',
        'AC_ANALYZER_FILESIZE_THRESHOLD' => '10'
      )
      expect(out).to include('Checking default artifacts')
      expect(status.exitstatus).to eq(0)
    end

    it 'succeeds when no artifact env var is set' do
      _out, _err, status = run_main(
        'AC_ANALYZER_FILESIZE_THRESHOLD' => '10',
        'AC_ANALYZER_FILESIZE_ACTION'    => 'fail'
      )
      expect(status.exitstatus).to eq(0)
    end

    it 'checks every default artifact that exists' do
      apk = make_file(File.join(tmpdir, 'app.apk'), 1)
      aab = make_file(File.join(tmpdir, 'app.aab'), 1)
      ipa = make_file(File.join(tmpdir, 'app.ipa'), 1)
      out, _err, status = run_main(
        'AC_APK_PATH'                    => apk,
        'AC_AAB_PATH'                    => aab,
        'AC_EXPORT_DIR'                  => tmpdir,
        'AC_ANALYZER_FILESIZE_THRESHOLD' => '10',
        'AC_ANALYZER_FILESIZE_ACTION'    => 'fail'
      )
      expect(status.exitstatus).to eq(0)
      expect(out).to include("Checking #{apk}")
      expect(out).to include("Checking #{aab}")
      expect(out).to include("Checking #{ipa}")
    end

    it 'fails when the APK is over the threshold' do
      _out, err, status = run_main(
        'AC_APK_PATH'                    => make_file(File.join(tmpdir, 'big.apk'), 20),
        'AC_ANALYZER_FILESIZE_THRESHOLD' => '10',
        'AC_ANALYZER_FILESIZE_ACTION'    => 'fail'
      )
      expect(status.exitstatus).not_to eq(0)
      expect(err).to match(/Failing the workflow/)
    end

    it 'fails when the AAB is over the threshold' do
      _out, err, status = run_main(
        'AC_AAB_PATH'                    => make_file(File.join(tmpdir, 'big.aab'), 20),
        'AC_ANALYZER_FILESIZE_THRESHOLD' => '10',
        'AC_ANALYZER_FILESIZE_ACTION'    => 'fail'
      )
      expect(status.exitstatus).not_to eq(0)
      expect(err).to match(/Failing the workflow/)
    end

    it 'fails when the IPA found in AC_EXPORT_DIR is over the threshold' do
      make_file(File.join(tmpdir, 'big.ipa'), 20)
      _out, err, status = run_main(
        'AC_EXPORT_DIR'                  => tmpdir,
        'AC_ANALYZER_FILESIZE_THRESHOLD' => '10',
        'AC_ANALYZER_FILESIZE_ACTION'    => 'fail'
      )
      expect(status.exitstatus).not_to eq(0)
      expect(err).to match(/Failing the workflow/)
    end

    it 'stops at the first artifact over the threshold' do
      apk = make_file(File.join(tmpdir, 'big.apk'), 20)
      aab = make_file(File.join(tmpdir, 'small.aab'), 1)
      out, _err, status = run_main(
        'AC_APK_PATH'                    => apk,
        'AC_AAB_PATH'                    => aab,
        'AC_ANALYZER_FILESIZE_THRESHOLD' => '10',
        'AC_ANALYZER_FILESIZE_ACTION'    => 'fail'
      )
      expect(status.exitstatus).not_to eq(0)
      expect(out).to include("Checking #{apk}")
      expect(out).not_to include("Checking #{aab}")
    end

    it 'only warns for an over-threshold artifact when the action is "warn"' do
      out, _err, status = run_main(
        'AC_APK_PATH'                    => make_file(File.join(tmpdir, 'big.apk'), 20),
        'AC_ANALYZER_FILESIZE_THRESHOLD' => '10',
        'AC_ANALYZER_FILESIZE_ACTION'    => 'warn'
      )
      expect(status.exitstatus).to eq(0)
      expect(out).to include('bigger than')
    end

    it 'skips artifacts whose paths do not exist' do
      out, _err, status = run_main(
        'AC_APK_PATH'                    => File.join(tmpdir, 'ghost.apk'),
        'AC_AAB_PATH'                    => File.join(tmpdir, 'ghost.aab'),
        'AC_ANALYZER_FILESIZE_THRESHOLD' => '1',
        'AC_ANALYZER_FILESIZE_ACTION'    => 'fail'
      )
      expect(status.exitstatus).to eq(0)
      expect(out).not_to include('Checking /')
    end

    it 'succeeds when AC_EXPORT_DIR holds no .ipa' do
      make_file(File.join(tmpdir, 'notes.txt'), 0)
      _out, _err, status = run_main(
        'AC_EXPORT_DIR'                  => tmpdir,
        'AC_ANALYZER_FILESIZE_THRESHOLD' => '1',
        'AC_ANALYZER_FILESIZE_ACTION'    => 'fail'
      )
      expect(status.exitstatus).to eq(0)
    end
  end

  describe 'component.yaml defaults' do
    it 'passes with the shipped defaults (threshold 200, action warn)' do
      _out, _err, status = run_main(
        'AC_APK_PATH'                    => make_file(File.join(tmpdir, 'app.apk'), 1),
        'AC_ANALYZER_FILESIZE_THRESHOLD' => '200',
        'AC_ANALYZER_FILESIZE_ACTION'    => 'warn'
      )
      expect(status.exitstatus).to eq(0)
    end

    it 'never raises for the default "warn" action, however large the artifact' do
      out, _err, status = run_main(
        'AC_APK_PATH'                    => make_file(File.join(tmpdir, 'huge.apk'), 500),
        'AC_ANALYZER_FILESIZE_THRESHOLD' => '200',
        'AC_ANALYZER_FILESIZE_ACTION'    => 'warn'
      )
      expect(status.exitstatus).to eq(0)
      expect(out).to include('bigger than')
    end
  end

  describe 'loading main.rb as a library' do
    it 'does not execute the script body when required' do
      out, _err, status = Open3.capture3(
        RbConfig.ruby, '-e', "require '#{MAIN_RB}'; puts 'loaded'"
      )
      expect(status.exitstatus).to eq(0)
      expect(out).to include('loaded')
      expect(out).not_to include('Checking')
    end
  end
end

# ─── Runner ───────────────────────────────────────────────────────────────────
if __FILE__ == $PROGRAM_NAME
  RSpec.configure do |config|
    config.add_formatter ReadableFormatter
    config.color = true
    config.order = :defined
  end

  exit RSpec::Core::Runner.run(['--order', 'defined'])
end
