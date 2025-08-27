require 'rack'
require_relative 'api'
require_relative 'health_checker'

class Application
  def initialize
    @api = Api.new
    @health_checker = HealthChecker.new(@api.instance_variable_get(:@client), @api.instance_variable_get(:@settings))
  end

  def call(env)
    @api.call(env)
  end

  def start_services
    @health_checker.start

    # Graceful shutdown
    trap('INT') { shutdown }
    trap('TERM') { shutdown }
  end

  def shutdown
    puts "\nShutting down..."
    @health_checker.stop
    @api.instance_variable_get(:@queue).stop_workers
    puts 'Shutdown complete'
    exit(0)
  end
end

if __FILE__ == $0
  app = Application.new
  app.start_services

  puts 'Starting server on port 9999...'
  puts 'Use rackup -p 9999 to start the server instead'
  puts 'This script is for direct execution testing only'
end
