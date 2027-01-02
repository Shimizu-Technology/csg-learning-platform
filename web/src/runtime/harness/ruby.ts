// Stand-in for the hardened Ruby check harness. It keeps the shape that matters to the frame: the
// secret is read and stdin closed before learner code runs, and the verdict leaves on fd 2. The
// full harness adds the assertion helpers and freezes Ruby's core classes.
import type { CheckVerdict } from '@shimizu/hafa-runtime/protocol'
import { NO_VERDICT, verdictFrom } from './verdict'

export const RUBY_HARNESS = String.raw`
->() {
  nonce = STDIN.read(64)
  STDIN.close
  require "json"
  report_io = IO.new(2, "w", autoclose: false)
  syswrite = IO.instance_method(:syswrite)
  pack = Array.instance_method(:pack)
  raise_error = Kernel.instance_method(:raise)
  binding_eval = Binding.instance_method(:eval)
  instance_eval = BasicObject.instance_method(:instance_eval)
  toplevel = TOPLEVEL_BINDING
  report = ->(word, detail = "") { syswrite.bind_call(report_io, "\n#{nonce} #{word} #{pack.bind_call([detail], "m0")}\n") }
  read = ->(name) { File.read("/csg/#{name}", encoding: "UTF-8") }
  files, settings, lines, check = JSON.parse(read.("files.json")), JSON.parse(read.("check.json")), JSON.parse(read.("authored_stdin.json")), read.("check.rb")
  needs_input = Class.new(Exception)
  failure = Class.new(StandardError)
  loaded = {}
  next_line = -> { lines.empty? ? raise_error.bind_call(nil, needs_input) : "#{lines.shift}\n" }

  Kernel.module_eval do
    define_method(:gets) { |*| next_line.call }
    define_method(:require_relative) do |path|
      from = caller_locations(1, 1).first.path
      # Ruby's own libraries use this too, and load from their own folders.
      return require(File.expand_path(path, File.dirname(from))) if from.start_with?("/")
      name = File.expand_path(path, "/#{File.dirname(from)}").delete_prefix("/")
      name += ".rb" unless name.end_with?(".rb")
      source = files[name] or raise_error.bind_call(nil, LoadError, "cannot load such file -- #{path}")
      return false if loaded[name]
      loaded[name] = true
      binding_eval.bind_call(toplevel, source, name, 1)
      true
    end
  end
  STDIN.singleton_class.define_method(:gets) { |*| next_line.call }

  context = Class.new do
    attr_reader :output, :source, :error
    define_method(:initialize) { |output, source, error| @output, @source, @error = output, source, error }
    define_method(:assert) { |condition, message = nil| raise_error.bind_call(nil, failure, message || "Assertion failed") unless condition }
  end
  entry = settings["entry_path"]
  error = begin
    binding_eval.bind_call(toplevel, files[entry], entry, 1)
    nil
  rescue needs_input
    return report.("NEEDS_INPUT")
  rescue SystemExit => exit
    exit.success? ? nil : "Program exited with status #{exit.status}"
  rescue Exception => raised
    "#{raised.class}: #{raised.message}"
  end
  STDOUT.flush
  return report.("NOT_RUN", "Not run: fix the error first") if error && !settings["reads_error"]
  begin
    instance_eval.bind_call(context.new(read.("stdout.txt"), files[entry], error), check, "check.rb", 1)
    report.("PASS")
  rescue failure => assertion
    report.("FAIL", assertion.message)
  rescue Exception => raised
    report.("FAIL", "#{raised.class}: #{raised.message}")
  end
}.call
nil
`

const WORDS: Record<string, string> = { PASS: 'pass', FAIL: 'fail', NOT_RUN: 'not_run', NEEDS_INPUT: 'needs_input' }

/** Reads the one line stamped with this check's secret. No line, or more than one, is an error. */
export function decodeRubyVerdict(fd2Raw: string, nonce: string): CheckVerdict {
  const lines = fd2Raw.split('\n').filter(line => line.startsWith(`${nonce} `))
  const [, word = '', detail = ''] = lines.length === 1 ? lines[0].split(' ') : []
  if (!Object.hasOwn(WORDS, word)) return { status: 'error', message: NO_VERDICT }
  const message = new TextDecoder().decode(Uint8Array.from(atob(detail), char => char.charCodeAt(0)))
  return verdictFrom(WORDS[word], message)
}
