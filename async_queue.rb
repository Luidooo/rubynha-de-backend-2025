class AsyncQueue
  MAX_SIZE = 50_000
  MAX_ATTEMPTS = 5

  def initialize(max_parallelism = 2)
    @queue = Queue.new
    @max_parallelism = max_parallelism
    @running = false
    @workers = []
  end

  def put(item)
    raise 'Queue is full' if @queue.size >= MAX_SIZE

    item_with_attempts = item.merge(attempts: 0) unless item.key?(:attempts)
    @queue.push(item_with_attempts || item)
  end

  def start_workers(payment_processor)
    return if @running

    @running = true
    @payment_processor = payment_processor

    @max_parallelism.times do |worker_id|
      @workers << Thread.new { worker_loop(worker_id) }
    end

    puts "Started #{@max_parallelism} workers"
  end

  def stop_workers
    @running = false
    @workers.each(&:join)
    @workers.clear
    puts 'All workers stopped'
  end

  def size
    @queue.size
  end

  private

  def worker_loop(worker_id)
    while @running
      begin
        item = @queue.pop(true) # non-blocking pop
        process_payment_async(item, worker_id)
      rescue ThreadError
        # Queue is empty, sleep briefly
        sleep(0.1)
      rescue StandardError => e
        puts "[ERROR] Worker #{worker_id}: #{e.message}"
        sleep(0.1)
      end
    end
  rescue StandardError => e
    puts "[FATAL] Worker #{worker_id} crashed: #{e.message}"
  end

  def process_payment_async(item, worker_id)
    requested_at = item[:requestedAt] || Time.now
    attempts = item[:attempts] || 0

    begin
      success = @payment_processor.call(item, requested_at)
      raise 'Payment failed' unless success

      puts "[SUCCESS] Worker #{worker_id}: #{item[:correlationId]}"
    rescue StandardError => e
      handle_payment_failure(item, attempts, worker_id, e)
    end
  end

  def handle_payment_failure(item, attempts, worker_id, error)
    correlation_id = item[:correlationId]

    if attempts + 1 >= MAX_ATTEMPTS
      puts "[PERMANENT_FAILURE] Worker #{worker_id}: #{correlation_id} after #{attempts + 1} attempts - #{error.message}"
      return
    end

    # Don't retry if it's a duplicate or validation error
    if error.message.include?('DUPLICATE') || error.message.include?('Invalid')
      puts "[NO_RETRY] Worker #{worker_id}: #{correlation_id} - #{error.message}"
      return
    end

    backoff_ms = [500 * (2**attempts), 10_000].min # Faster retries, lower max
    puts "[RETRY] Worker #{worker_id}: #{correlation_id} attempt #{attempts + 1}, backoff #{backoff_ms}ms"

    Thread.new do
      sleep(backoff_ms / 1000.0)
      begin
        # Don't retry if payment was already processed by another worker
        if item[:storage]&.payment_exists?(correlation_id)
          puts "[SKIP_RETRY] Worker #{worker_id}: #{correlation_id} already processed"
        else
          put(item.merge(attempts: attempts + 1))
        end
      rescue StandardError => e
        puts "[QUEUE_ERROR] Worker #{worker_id}: #{e.message}"
      end
    end
  end
end
