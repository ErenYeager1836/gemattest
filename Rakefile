# frozen_string_literal: true

require "bundler/gem_tasks"
require "rake/testtask"

Rake::TestTask.new(:test) do |t|
  t.libs << "test" << "lib"
  t.test_files = FileList["test/test_*.rb"]
  t.warning = false
end

task default: :test

Rake::TestTask.new(:live) do |t|
  t.libs << "test" << "lib"
  t.test_files = FileList["test/live/test_*.rb"]
  t.warning = false
end
