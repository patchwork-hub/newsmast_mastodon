# frozen_string_literal: true

require "date"
require "yaml"
require_relative "../upgrade/starting_points"

# The jobs with a matrix that a release commit must have run, from the policy
# and the lists in that commit, and from the release tags. Never from the run.
module ReleaseMatrix
  POLICY = "config/release_matrix.yml"
  STARTING_POINTS = "starting_points"
  DATABASE = "upgrade-verification / database-upgrade"

  class Error < StandardError; end

  # matrices: { job => values }. starting_points: { tag => what
  # script/upgrade/starting_points.rb says about it }.
  Plan = Struct.new(:matrices, :starting_points, :security_jobs, keyword_init: true)

  module_function

  # before: when CI picked its starting points. Later tags weren't there.
  def resolve(root, sha:, target:, before:)
    read = ->(path) { show(root, sha, path) }
    policy = load_policy(read.call(POLICY))
    points = StartingPoints.resolve(root, target: target, candidate: sha, before: before, read: read).points
    matrices = policy["matrices"].merge(DATABASE => points.map { |point| point["tag"] })
    Plan.new(matrices: matrices, starting_points: points.to_h { |point| [ point["tag"], point ] }, security_jobs: policy["security_jobs"])
  rescue StartingPoints::Error, PreviousRelease::Error, Psych::Exception => e
    raise Error, "The expected jobs can't be worked out: #{e.message}"
  end

  def show(root, sha, path)
    PreviousRelease.git(root, "cat-file", "-e", "#{sha}^{commit}")
    begin
      PreviousRelease.git(root, "show", "#{sha}:#{path}")
    rescue PreviousRelease::Error
      raise Error, "#{path} is not in #{sha}"
    end
  rescue PreviousRelease::Error
    raise Error, "#{sha} is not in this checkout. Fetch it together with the release tags: git fetch --tags origin"
  end

  def load_policy(text)
    data = YAML.safe_load(text)
    matrices, security = data.values_at("matrices", "security_jobs") if data.is_a?(Hash)
    valid = matrices.is_a?(Hash) && matrices[DATABASE] == STARTING_POINTS && values?(security) && matrices.except(DATABASE).values.all? { |values| values?(values) }
    raise Error, "#{POLICY} needs matrices and security_jobs, each a list of different names, and #{DATABASE}: #{STARTING_POINTS}" unless valid

    data
  end

  def values?(list) = list.is_a?(Array) && list.any? && list.all?(String) && list.uniq == list
end
