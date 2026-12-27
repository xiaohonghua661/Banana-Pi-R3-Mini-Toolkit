# 按 /etc/r3mini-mesl-relay/map.yaml 把运行配置里的节点入口换成中转（绕过 hook 的 DoH 预检，
# 中转主机已由 hosts 固定、直连实测可用）。只改 server/port/sni，密码等照用当前订阅。
require 'yaml'
cfg_path, map_path = ARGV
cfg = YAML.load_file(cfg_path, aliases: true)
map = YAML.load_file(map_path)
changed = 0
skipped = []
Array(cfg['proxies']).each do |p|
  m = map[p['name']]
  next unless m.is_a?(Hash)
  unless m['type'].to_s == p['type'].to_s
    skipped << "#{p['name']}(type #{p['type']} != #{m['type']})"
    next
  end
  next if p['server'] == m['server'] && p['port'].to_s == m['port'].to_s

  p['server'] = m['server']
  p['port'] = m['port']
  p['sni'] = m['sni'] if m['sni']
  changed += 1
end
tmp = "#{cfg_path}.relay.new"
File.write(tmp, YAML.dump(cfg))
File.rename(tmp, cfg_path)
puts "APPLIED changed=#{changed} skipped=#{skipped.size} #{skipped.first(3).join(' ')}"
