require 'json'
require 'rack'
require 'time'
require_relative 'payment_client'
require_relative 'payment_storage'
require_relative 'async_queue'

class Api
  def initialize
    @settings = {
      pp_default: ENV['PP_DEFAULT'] || 'http://payment-processor-default:8080',
      pp_fallback: ENV['PP_FALLBACK'] || 'http://payment-processor-fallback:8080'
    }

    @storage = PaymentStorage.new
    @client = PaymentClient.new(@storage, @settings)
    @queue = AsyncQueue.new(2)

    @queue.start_workers(method(:process_payment))

    puts 'API initialized with settings:'
    puts "  Default Gateway: #{@settings[:pp_default]}"
    puts "  Fallback Gateway: #{@settings[:pp_fallback]}"
  end

  def call(env)
    request = Rack::Request.new(env)

    case [request.request_method, request.path_info]
    when ['POST', '/payments']
      handle_payment(request)
    when ['GET', '/payments-summary']
      handle_summary(request)
    when ['POST', '/payments/purge']
      handle_purge
    when ['GET', '/health']
      handle_health
    else
      [404, { 'content-type' => 'application/json' }, ['{"error":"Not Found"}']]
    end
  rescue StandardError => e
    puts "[ERROR] Request failed: #{e.message}"
    [500, { 'content-type' => 'application/json' }, ['{"error":"Internal Server Error"}']]
  end

  private

  def handle_payment(request)
    body = request.body.read
    return [400, { 'content-type' => 'application/json' }, ['{"error":"Empty body"}']] if body.empty?

    data = JSON.parse(body)

    correlation_id = data['correlationId']
    amount = data['amount']

    unless correlation_id
      return [400, { 'content-type' => 'application/json' },
              ['{"error":"Missing correlationId"}']]
    end
    return [400, { 'content-type' => 'application/json' }, ['{"error":"Missing amount"}']] unless amount

    unless amount.is_a?(Numeric) && amount > 0
      return [400, { 'content-type' => 'application/json' },
              ['{"error":"Invalid amount"}']]
    end

    payment_item = {
      correlationId: correlation_id,
      amount: amount.to_f,
      requestedAt: Time.now
    }

    @queue.put(payment_item)

    [202, { 'content-type' => 'application/json' }, ['{"status":"accepted"}']]
  rescue JSON::ParserError
    [400, { 'content-type' => 'application/json' }, ['{"error":"Invalid JSON"}']]
  rescue RuntimeError => e
    raise e unless e.message == 'Queue is full'

    [503, { 'content-type' => 'application/json' }, ['{"error":"Service unavailable - queue full"}']]
  end

  def handle_summary(request)
    from_param = request.params['from']
    to_param = request.params['to']

    from_date = nil
    to_date = nil

    from_date = Time.parse(from_param) if from_param && !from_param.empty?

    to_date = Time.parse(to_param) if to_param && !to_param.empty?

    summary = @storage.get_summary(from_date, to_date)

    [200, { 'content-type' => 'application/json' }, [summary.to_json]]
  rescue ArgumentError
    [400, { 'content-type' => 'application/json' }, ['{"error":"Invalid date format"}']]
  end

  def handle_purge
    @storage.purge_payments
    [200, { 'content-type' => 'application/json' }, ['{"status":"purged"}']]
  rescue StandardError => e
    puts "[ERROR] Purge failed: #{e.message}"
    [500, { 'content-type' => 'application/json' }, ['{"error":"Purge failed"}']]
  end

  def handle_health
    queue_size = @queue.size

    health_info = {
      status: 'healthy',
      queue_size: queue_size,
      timestamp: Time.now.iso8601
    }

    [200, { 'content-type' => 'application/json' }, [health_info.to_json]]
  rescue StandardError => e
    puts "[ERROR] Health check failed: #{e.message}"
    [500, { 'content-type' => 'application/json' }, ['{"error":"Health check failed"}']]
  end

  def process_payment(item, requested_at)
    correlation_id = item[:correlationId]
    amount = item[:amount]

    begin
      # Check for duplicate before processing
      if @storage.payment_exists?(correlation_id)
        puts "[DUPLICATE] Payment #{correlation_id} already processed"
        return true
      end

      # Try to acquire processing lock
      unless @storage.mark_processing(correlation_id)
        puts "[CONCURRENT] Payment #{correlation_id} being processed by another worker"
        return true
      end

      gateway_info = @client.get_healthier_gateway
      gateway_url = gateway_info[0]
      processor_name = gateway_info[1]

      puts "[PROCESSING] #{correlation_id} via #{processor_name} (#{gateway_url})"

      success = @client.send_payment(gateway_url, correlation_id, amount, requested_at)

      if success
        saved = @storage.save_payment(correlation_id, amount, processor_name, requested_at)
        if saved
          puts "[SUCCESS] Payment #{correlation_id} processed via #{processor_name}"
          true
        else
          puts "[DUPLICATE] Payment #{correlation_id} was processed by another worker"
          @storage.release_processing_lock(correlation_id)
          true
        end
      else
        puts "[FAILED] Payment #{correlation_id} failed via #{processor_name}"
        @storage.release_processing_lock(correlation_id)
        false
      end
    rescue StandardError => e
      puts "[ERROR] Processing payment #{correlation_id}: #{e.message}"
      @storage.release_processing_lock(correlation_id) if correlation_id
      false
    end
  end
end
