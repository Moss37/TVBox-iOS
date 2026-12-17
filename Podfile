source 'https://cdn.cocoapods.org/'

platform :ios, '16.0'

# iOS 端共享的 pods(TVBox / TVBoxPad 都引)
def ios_pods
  pod 'IJKMediaFramework', :podspec => 'https://github.com/debugly/ijkplayer/releases/download/k0.8.9/IJKMediaFramework.spec.json'
  pod 'MobileVLCKit', '3.6.0b10'
  pod 'VLCMediaLibraryKit', '0.11.0b2'
  pod 'DTCoreText'
  pod 'CocoaLumberjack/Swift'
end

target 'TVBox' do
  use_frameworks!
  ios_pods
end

target 'TVBoxPad' do
  use_frameworks!
  ios_pods
end

target 'TVBoxMac' do
  use_frameworks!
  platform :osx, '13.0'
  # macOS 稳定版 VLCKit(vendor binary framework,osx >= 10.9,无依赖)
  pod 'VLCKit', '3.7.3'
  pod 'CocoaLumberjack/Swift'
end

target 'TVBoxTV' do
  use_frameworks!
  platform :tvos, '16.0'
  # tvOS 版 VLCKit(module 名 TVVLCKit,API 同 MobileVLCKit;带自定义 header 的流必须 VLC 承载)
  # 锁 3.7.3 = 本机 CocoaPods 缓存里已解压的完整版本(含 tvOS device+simulator 切片),避免 81MB 外网下载。
  pod 'TVVLCKit', '3.7.3'
  pod 'CocoaLumberjack/Swift'
end

post_install do |installer|
  installer.pods_project.targets.each do |target|
    target.build_configurations.each do |config|
      if config.build_settings.key?('TVOS_DEPLOYMENT_TARGET')
        # tvOS pod:统一部署目标,关闭签名(与 app target 一致,模拟器构建)
        config.build_settings['TVOS_DEPLOYMENT_TARGET'] = '16.0'
        config.build_settings['CODE_SIGNING_ALLOWED'] = 'NO'
      elsif config.build_settings.key?('IPHONEOS_DEPLOYMENT_TARGET')
        # iOS pod:统一部署目标,关闭签名(与 app target 一致,模拟器构建)
        config.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = '16.0'
        config.build_settings['CODE_SIGNING_ALLOWED'] = 'NO'
      else
        # macOS pod(VLCKit):保留签名,ad-hoc
        config.build_settings['CODE_SIGNING_ALLOWED'] = 'YES'
        config.build_settings['CODE_SIGN_IDENTITY'] = '-'
      end
    end
  end
end
