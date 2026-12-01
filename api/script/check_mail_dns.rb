#!/usr/bin/env ruby

require "resolv"

selectors = {
  "codeschoolofguam.com" => %w[clk clk2 s1 s2],
  "clkmail.codeschoolofguam.com" => [],
  "shimizu-technology.com" => %w[resend],
  "send.shimizu-technology.com" => []
}
# Additional senders: ruby script/check_mail_dns.rb example.org:selector1,selector2
ARGV.each do |argument|
  domain, names = argument.split(":", 2)
  selectors[domain] = (selectors.fetch(domain, []) + names.to_s.split(",")).uniq
end
from = ENV.fetch("RESEND_FROM_EMAIL", "")[/@([a-z0-9.-]+)(?=>?\s*\z)/i, 1]
selectors[from.downcase] ||= [] if from

def records(dns, name, type)
  dns.getresources(name, type).map { |record| record.respond_to?(:strings) ? record.strings.join : record.name.to_s }
end

def report(label, absent: "no record returned")
  values = yield
  puts "  #{label}: #{values.empty? ? absent : values.join(' | ')}"
rescue Resolv::ResolvTimeout
  puts "  #{label}: timeout"
end

resolver_config = Resolv::DNS::Config.default_config_hash.slice(:nameserver, :search, :ndots)
Resolv::DNS.open(resolver_config.merge(raise_timeout_errors: true)) do |dns|
  dns.timeouts = [ 2, 3 ]
  txt = Resolv::DNS::Resource::IN::TXT
  cname = Resolv::DNS::Resource::IN::CNAME
  selectors.each do |domain, names|
    puts domain
    report("CNAME") { records(dns, domain, cname) }
    report("SPF") { records(dns, domain, txt).grep(/\Av=spf1\b/i) }
    report("DMARC", absent: "no explicit record returned; parent policy may apply") do
      records(dns, "_dmarc.#{domain}", txt).grep(/\Av=DMARC1\b/i)
    end
    puts "  DKIM: no selectors configured for this lookup" if names.empty?
    names.each do |selector|
      owner = "#{selector}._domainkey.#{domain}"
      report("DKIM #{selector}") { records(dns, owner, cname) + records(dns, owner, txt) }
    end
  end
end
