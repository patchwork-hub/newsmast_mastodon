# frozen_string_literal: true

# Quick checks of a pull request before CI starts its long jobs
# (`verification-scope` in .github/workflows/ci.yml):
#
# - No focused example (`fit`, `focus: true`, `:focus`). RSpec would run only
#   that one. In CI spec/spec_helper.rb runs the others as well, so a form that
#   this misses can't hide them.
# - The manifests that decide which tests an upgrade needs can be read.
#   Their content is checked by spec/compatibility and script/ci/check_coverage.rb.
#
#   ruby script/ci/preflight.rb
#
# Standard library only, and Ripper rather than Prism: it runs with the
# runner's own Ruby.

require "date"
require "ripper"
require "yaml"

module Preflight
  ROOT = File.expand_path("../..", __dir__)
  MANIFESTS = %w[config/override_tests.yml config/upgrade_coverage.yml config/upgrade_policy.yml
                 config/method_baselines.yml config/override_baselines.yml
                 config/feature_suites.yml config/feature_changes.yml].freeze
  FEATURES = "config/features/*.yml"

  FOCUSED_METHODS = %w[fit fdescribe fcontext fspecify fexample focus].freeze
  # What follows a call that defines an example or a group.
  ARGUMENT = %i[on_tstring_beg on_const on_lparen on_lbrace on_symbeg on_heredoc_beg on_ident].freeze
  # The calls that take `:focus` or `focus: true` as metadata.
  EXAMPLES = %w[it specify example describe context feature scenario xit xdescribe xcontext].freeze
  IGNORED = %i[on_sp on_comment on_ignored_nl].freeze

  module_function

  def focused_lines(source)
    tokens = Ripper.lex(source).reject { |token| IGNORED.include?(token[1]) }
    tokens.each_index.select { |i| focused_call?(tokens, i) || focus_label?(tokens, i) || focus_symbol?(tokens, i) }
          .map { |i| tokens[i][0][0] }.uniq
  end

  def focused_call?(tokens, index)
    _, type, text = tokens[index]
    return false unless type == :on_ident && FOCUSED_METHODS.include?(text)

    before = index.zero? ? nil : tokens[index - 1]
    return false if before && (before[1] == :on_symbeg || before[2] == "def")
    return false if before && before[1] == :on_period && tokens[index - 2][2] != "RSpec"

    following = tokens[index + 1]
    !following.nil? && (ARGUMENT.include?(following[1]) || following[2] == "::" || (following[1] == :on_kw && following[2] == "do"))
  end

  # `focus: true` and `"focus": true`
  def focus_label?(tokens, index)
    _, type, text = tokens[index]
    value = index + 1 if type == :on_label && text == "focus:"
    value = index + 2 if type == :on_tstring_content && text == "focus" && tokens[index + 1]&.at(1) == :on_label_end
    !value.nil? && !%w[false nil].include?(tokens[value]&.at(2)) && metadata?(tokens, index)
  end

  def focus_symbol?(tokens, index)
    tokens[index][1] == :on_symbeg && tokens[index][2] == ":" && tokens[index + 1]&.at(2) == "focus" && metadata?(tokens, index)
  end

  # Whether the token is an argument of a call that defines an example or a
  # group. `focus` is also a parameter of Mastodon's media API. Goes back to the
  # start of the call, over arguments that are calls themselves.
  def metadata?(tokens, index)
    depth = 0
    (index - 1).downto(0) do |i|
      _, type, text = tokens[i]
      case type
      when :on_rparen, :on_rbrace, :on_rbracket then depth += 1
      when :on_lparen, :on_lbrace, :on_lbracket
        return type == :on_lparen && i.positive? && EXAMPLES.include?(tokens[i - 1][2]) if depth.zero?

        depth -= 1
      when :on_nl, :on_semicolon then return false if depth.zero?
      when :on_ident then return true if depth.zero? && EXAMPLES.include?(text)
      end
    end
    false
  end

  def manifest_problem(path)
    return "is missing" unless File.file?(path)

    content = YAML.safe_load_file(path, permitted_classes: [ Date ], aliases: true)
    "has no entries" unless (content.is_a?(Hash) || content.is_a?(Array)) && content.any?
  rescue Psych::Exception => e
    "can't be read: #{e.message.lines.first.strip}"
  end

  def run(root: ROOT, out: $stdout)
    problems = Dir.glob("spec/**/*.rb", base: root).sort.flat_map do |path|
      focused_lines(File.read(File.join(root, path), encoding: "UTF-8")).map do |line|
        "::error file=#{path},line=#{line}::Focused example. Only it would run; remove the focus."
      end
    end
    (MANIFESTS + Dir.glob(FEATURES, base: root).sort).each do |path|
      problem = manifest_problem(File.join(root, path))
      problems << "::error file=#{path}::#{path} #{problem}." if problem
    end

    out.puts problems.empty? ? "Preflight: OK" : problems
    problems.empty? ? 0 : 1
  end
end

exit Preflight.run if $PROGRAM_NAME == __FILE__
