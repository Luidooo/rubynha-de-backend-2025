class HealthChecker
  HEALTH_CHECK_INTERVAL = 30 # seconds

  def initialize(client, settings)
    @client = client
    @settings = settings
    @running = false
    @health_thread = nil
  end

  def start
    return if @running

    @running = true
    @health_thread = Thread.new { health_check_loop }
    puts 'Health checker started'
  end

  def stop
    @running = false
    @health_thread&.join
    puts 'Health checker stopped'
  end

  private

  def health_check_loop
    while @running
      begin
        check_gateways
        sleep(HEALTH_CHECK_INTERVAL)
      rescue StandardError => e
        puts "[HEALTH_CHECK ERROR] #{e.message}"
        sleep(5) # Shorter sleep on error
      end
    end
  end

  def check_gateways
    default_health = @client.get_health(@settings[:pp_default])
    fallback_health = @client.get_health(@settings[:pp_fallback])

    puts "[HEALTH] Default: failing=#{default_health['failing']}, rt=#{default_health['minResponseTime']}ms"
    puts "[HEALTH] Fallback: failing=#{fallback_health['failing']}, rt=#{fallback_health['minResponseTime']}ms"

    # Select healthier gateway
    selected_gateway = select_gateway(default_health, fallback_health)

    # Update cache
    @client.update_gateway_cache(selected_gateway)

    puts "[HEALTH] Selected gateway: #{selected_gateway[1]} (#{selected_gateway[0]})"
  end

  def select_gateway(default_health, fallback_health)
    # If default is not failing, prefer it
    return [@settings[:pp_default], 'default'] unless default_health['failing']

    # If default is failing but fallback is not, use fallback
    return [@settings[:pp_fallback], 'fallback'] if default_health['failing'] && !fallback_health['failing']

    # Both failing or both healthy - choose by response time
    if default_health['minResponseTime'] <= fallback_health['minResponseTime']
      [@settings[:pp_default], 'default']
    else
      [@settings[:pp_fallback], 'fallback']
    end
  end
end
