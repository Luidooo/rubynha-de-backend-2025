require 'redis'
require 'json'

class PaymentStorage
  ZSET_KEY = 'payments_by_date'.freeze
  PROCESSED_KEY = 'processed_payments'.freeze
  PROCESSING_KEY = 'processing_payments'.freeze
  LOCK_TTL = 30 # seconds

  def initialize
    @redis = Redis.new(url: ENV['REDIS_URL'] || 'redis://localhost:6379')
  end

  def mark_processing(correlation_id)
    # Try to acquire lock for processing
    lock_key = "lock:#{correlation_id}"
    acquired = @redis.set(lock_key, 'processing', nx: true, ex: LOCK_TTL)

    if acquired
      @redis.sadd(PROCESSING_KEY, correlation_id)
      true
    else
      false # Another worker is already processing this
    end
  rescue StandardError => e
    puts "Error marking processing: #{e.message}"
    false
  end

  def release_processing_lock(correlation_id)
    lock_key = "lock:#{correlation_id}"
    @redis.multi do |multi|
      multi.del(lock_key)
      multi.srem(PROCESSING_KEY, correlation_id)
    end
  rescue StandardError => e
    puts "Error releasing lock: #{e.message}"
  end

  def save_payment(correlation_id, amount, processor, requested_at)
    # Double-check for duplicate (race condition protection)
    return false if payment_exists?(correlation_id)

    timestamp = requested_at.to_f

    payment_data = {
      correlation_id: correlation_id,
      amount: amount.to_f,
      processor: processor,
      requested_at: timestamp,
      processed_at: Time.now.to_f
    }

    payment_json = payment_data.to_json

    # Use transaction to ensure atomicity
    result = @redis.multi do |multi|
      multi.zadd(ZSET_KEY, timestamp, payment_json)
      multi.sadd(PROCESSED_KEY, correlation_id)
    end

    # Release processing lock after successful save
    release_processing_lock(correlation_id)

    result && result.all?
  rescue StandardError => e
    puts "Error saving payment: #{e.message}"
    release_processing_lock(correlation_id)
    false
  end

  def payment_exists?(correlation_id)
    @redis.sismember(PROCESSED_KEY, correlation_id)
  rescue StandardError => e
    puts "Error checking payment existence: #{e.message}"
    false
  end

  def get_summary(from_date = nil, to_date = nil)
    min_score = from_date ? from_date.to_f.to_s : '-inf'
    max_score = to_date ? to_date.to_f.to_s : '+inf'

    payments = @redis.zrangebyscore(ZSET_KEY, min_score, max_score)

    summary = {
      'default' => { 'totalRequests' => 0, 'totalAmount' => 0.0 },
      'fallback' => { 'totalRequests' => 0, 'totalAmount' => 0.0 }
    }

    payments.each do |payment_json|
      payment_data = JSON.parse(payment_json)
      processor = payment_data['processor']
      amount = payment_data['amount'].to_f

      next unless processor && amount > 0

      if summary[processor]
        summary[processor]['totalRequests'] += 1
        summary[processor]['totalAmount'] += amount
      end
    rescue JSON::ParserError => e
      puts "Error parsing payment JSON: #{e.message}"
      next
    end

    # Round amounts to avoid floating point precision issues
    summary['default']['totalAmount'] = summary['default']['totalAmount'].round(2)
    summary['fallback']['totalAmount'] = summary['fallback']['totalAmount'].round(2)

    summary
  end

  def purge_payments
    @redis.multi do |multi|
      multi.del(ZSET_KEY)
      multi.del(PROCESSED_KEY)
    end
  end

  def redis_client
    @redis
  end
end
