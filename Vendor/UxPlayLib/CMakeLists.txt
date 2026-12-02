# Builds only UxPlay's AirPlay receiver library (lib/), without its GStreamer renderers
# or the uxplay program. Mova decodes video and audio itself with VideoToolbox/AudioToolbox.
cmake_minimum_required(VERSION 3.13)
project(mova_uxplay C)
set(CMAKE_C_STANDARD 99)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_C_EXTENSIONS ON)
set(UXPLAY ${CMAKE_CURRENT_SOURCE_DIR}/../UxPlay)
# Same choices as UxPlay's own top-level CMakeLists on macOS: Apple's Bonjour (dns_sd.h)
# with peer-to-peer support.
add_definitions(-DEXTERNAL_DNS_SD -DUXPLAY_HAVE_APPLE_P2P)
add_subdirectory(${UXPLAY}/lib/dns_sd dns_sd)
add_subdirectory(${UXPLAY}/lib/llhttp llhttp)
add_subdirectory(${UXPLAY}/lib/playfair playfair)
add_subdirectory(${UXPLAY}/lib/fairplay_v2 fairplay_v2)
add_subdirectory(${UXPLAY}/lib lib)
