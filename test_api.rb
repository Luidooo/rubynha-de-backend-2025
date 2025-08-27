#!/usr/bin/env ruby

require_relative 'api'
require 'rack/test'

puts '🧪 Testando a API Ruby...'

# Test 1: Inicialização básica
puts "\n1️⃣ Testando inicialização..."
begin
  api = Api.new
  puts '✅ API inicializada com sucesso!'
rescue StandardError => e
  puts "❌ Erro na inicialização: #{e.message}"
  exit 1
end

# Test 2: Teste de chamada básica
puts "\n2️⃣ Testando estrutura Rack..."
env = {
  'REQUEST_METHOD' => 'GET',
  'PATH_INFO' => '/health',
  'rack.input' => StringIO.new
}

begin
  status, = api.call(env)
  puts "✅ Chamada Rack funcionando! Status: #{status}"
rescue StandardError => e
  puts "❌ Erro na chamada Rack: #{e.message}"
end

puts "\n🎉 Testes básicos concluídos!"
puts '🚀 Para testar com servidor real, rode: ruby main.rb'
