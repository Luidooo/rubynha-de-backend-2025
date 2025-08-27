require 'net/http'
require 'json'
require 'uri'
require 'timeout'

class PaymentClient
  CACHE_KEY = 'gateway_status'.freeze
  CACHE_TTL = 5 # seconds

  def initialize(storage, settings)
    @storage = storage
    @settings = settings
    @local_cache = { cache: nil, timestamp: 0 }
  end

  def get_health(url)
    uri = URI("#{url}/payments/service-health")

    begin
      response = Timeout.timeout(2) do # Increased from 1s
        Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https') do |http|
          http.read_timeout = 2
          http.open_timeout = 1
          http.get(uri.path)
        end
      end

      if response.code == '200'
        data = JSON.parse(response.body)
        {
          'failing' => data['failing'] || false,
          'minResponseTime' => data['minResponseTime'] || 0
        }
      else
        puts "[WARN] Health check failed with status: #{response.code}"
        { 'failing' => true, 'minResponseTime' => 10_000 }
      end
    rescue Timeout::Error => e
      puts "[WARN] Health check timeout for #{url}: #{e.message}"
      { 'failing' => true, 'minResponseTime' => 10_000 }
    rescue StandardError => e
      puts "[WARN] Health check error for #{url}: #{e.message}"
      { 'failing' => true, 'minResponseTime' => 10_000 }
    end
  end

  def send_payment(dest_url, correlation_id, amount, requested_at)
    uri = URI("#{dest_url}/payments")

    payload = {
      correlationId: correlation_id,
      amount: amount,
      requestedAt: requested_at.iso8601
    }

    begin
      response = Timeout.timeout(10) do
        Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https') do |http|
          http.read_timeout = 10

          request = Net::HTTP::Post.new(uri.path)
          request['Content-Type'] = 'application/json'
          request['Connection'] = 'keep-alive'
          request['X-Rinha-Token'] = '123' # TOKEN OBRIGATÓRIO!
          request.body = payload.to_json

          http.request(request)
        end
      end

      if response.code == '200'
        true
      else
        puts "[ERROR] Payment processor returned status: #{response.code}"
        puts "[ERROR] Response body: #{response.body}" if response.body
        false
      end
    rescue Timeout::Error, StandardError => e
      puts "[ERROR] Payment request failed: #{e.message}"
      false
    end
  end

  def get_healthier_gateway
    now = Time.now.to_f

    # Check local cache first
    return @local_cache[:cache] if @local_cache[:cache] && (now - @local_cache[:timestamp]) < CACHE_TTL

    # Check Redis cache
    begin
      cached = @storage.redis_client.get(CACHE_KEY)
      if cached
        cached_data = JSON.parse(cached)
        @local_cache = { cache: cached_data['data'], timestamp: now }
        return cached_data['data']
      end
    rescue StandardError => e
      puts "[WARN] Cache read error: #{e.message}"
    end

    # Default fallback
    default_gateway = [@settings[:pp_default], 'default']
    @local_cache = { cache: default_gateway, timestamp: now }
    default_gateway
  end

  def update_gateway_cache(gateway_data)
    cache_data = {
      data: gateway_data,
      ts: Time.now.to_f
    }

    begin
      @storage.redis_client.setex(CACHE_KEY, CACHE_TTL * 2, cache_data.to_json)
    rescue StandardError => e
      puts "[ERROR] Failed to update gateway cache: #{e.message}"
    end
  end
end
