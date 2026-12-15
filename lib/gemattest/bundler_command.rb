# frozen_string_literal: true

require_relative "cli"

module Gemattest
  # `bundle attest ...` runs the same commands as the gemattest executable.
  class BundlerCommand < Bundler::Plugin::API
    command "attest"

    def exec(_command, args)
      args = ["--help"] if args.empty?
      code = CLI.start(args)
      exit(code) unless code.zero?
    end
  end
end
