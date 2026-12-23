# frozen_string_literal: true

require "fileutils"
require "stringio"
require "tmpdir"
require_relative "../../../script/ci/preflight"

RSpec.describe Preflight do
  def focused(source) = described_class.focused_lines(source)

  describe "focused examples" do
    [
      %(fit "works" do), %(fdescribe Thing do), %(RSpec.fdescribe "x" do), %(fcontext("when") { }), %(fspecify { }), %(focus "x" do),
      %(it "works", :focus do), %(it "works", focus: true do), %(it("works", :slow, :focus) { }), %(it "works", :focus => true do),
      %(it "works", "focus": true do), %(fdescribe ::Thing do), %(fit name do), %(RSpec.describe Thing, :focus do)
    ].each do |line|
      it "finds `#{line}`" do
        expect(focused("# frozen_string_literal: true\n\n#{line}\nend\n")).to eq([ 3 ])
      end
    end

    it "finds metadata on a later line of the call" do
      expect(focused(%(it "works",\n   :focus do\nend\n))).to eq([ 2 ])
    end

    [
      %(it "is a good fit" do), %(# fit "works" do), %(config.filter_run_when_matching :focus), %(fit = 1), %(box.fit "x"), %(element.focus),
      %(it "works", focus: false do), %(expect(page).to have_css(":focus")), %(def fit(text) = text),
      %(post "/x", params: { focus: "0,0" }), %(it("works") { expect(json[:focus]).to eq("0,0") }), %(expect(json).to include(:focus)),
      %(config.filter_run_when_matching(:focus)), %(let(:focus) { "0,0" }), %(update(media, focus: "0,0"))
    ].each do |line|
      it "ignores `#{line}`" do
        expect(focused("#{line}\n")).to be_empty
      end
    end
  end

  describe ".run" do
    around { |example| Dir.mktmpdir { |dir| @root = dir; example.run } }

    def write(path, text)
      FileUtils.mkdir_p(File.dirname(File.join(@root, path)))
      File.write(File.join(@root, path), text)
    end

    def run
      out = StringIO.new
      [ described_class.run(root: @root, out: out), out.string ]
    end

    before { described_class::MANIFESTS.each { |path| write(path, "key: value\n") } }

    it "passes specs and manifests that are in order" do
      write("spec/a_spec.rb", %(it "works" do\nend\n))
      expect(run.first).to eq(0)
    end

    it "names every focused example, also in shared examples" do
      write("spec/a_spec.rb", %(fit "works" do\nend\n))
      write("spec/support/shared.rb", %(\nit "works", :focus do\nend\n))
      code, output = run
      expect(code).to eq(1)
      expect(output).to include("::error file=spec/a_spec.rb,line=1::", "::error file=spec/support/shared.rb,line=2::")
    end

    it "rejects a manifest that is missing, broken or empty" do
      broken, empty, missing = described_class::MANIFESTS
      write(broken, "a: [")
      write(empty, "")
      FileUtils.rm(File.join(@root, missing))
      code, output = run
      expect(code).to eq(1)
      expect(output.scan(/::error file=([^:,]+)/).flatten).to contain_exactly(broken, empty, missing)
    end

    it "rejects a feature that can't be read" do
      write("config/features/drafts.yml", "id: drafts\n")
      write("config/features/broken.yml", "a: [")
      code, output = run
      expect(code).to eq(1)
      expect(output.scan(/::error file=([^:,]+)/).flatten).to eq([ "config/features/broken.yml" ])
    end
  end

  it "passes this repository" do
    out = StringIO.new
    expect(described_class.run(out: out)).to eq(0), out.string
  end
end
