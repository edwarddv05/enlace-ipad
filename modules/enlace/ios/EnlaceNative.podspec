Pod::Spec.new do |s|
  s.name           = 'EnlaceNative'
  s.version        = '1.0.0'
  s.summary        = 'Cliente nativo de MoonlightWeb'
  s.author         = 'Enlace'
  s.homepage       = 'https://example.invalid'
  s.license        = 'MIT'
  s.platforms      = { :ios => '17.0' }
  s.swift_version  = '5.9'
  s.source         = { :path => '.' }
  s.static_framework = true
  s.dependency 'ExpoModulesCore'
  s.source_files = 'EnlaceModule.swift', 'Core/**/*.swift', 'Stream/**/*.swift', 'Windows/**/*.swift'
  # Lo descarga y verifica scripts/webrtc.sh
  s.vendored_frameworks = 'Frameworks/WebRTC.xcframework'
  s.frameworks = 'VideoToolbox', 'CoreMedia', 'CoreVideo', 'Metal', 'QuartzCore', 'AVFoundation', 'MediaPlayer', 'GameController', 'CryptoKit', 'Security'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES', 'SWIFT_STRICT_CONCURRENCY' => 'minimal' }
end
