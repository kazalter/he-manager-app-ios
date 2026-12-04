cmake_minimum_required(VERSION 3.20)
project(HECubism LANGUAGES CXX OBJCXX)

set(CMAKE_CXX_STANDARD 14)
set(CMAKE_OBJCXX_STANDARD 14)
set(FRAMEWORK_SOURCE Metal)

add_subdirectory("${CUBISM_SDK}/Framework" Framework)
target_compile_definitions(Framework PUBLIC CSM_TARGET_IPHONE_ES2)
if(HE_BUILD_SHADERS)
  # The SDK declares .air files as dependencies, but only .metallib files as
  # outputs. Stage its shader project with dependencies on the actual outputs.
  set(shader_source "${CUBISM_SDK}/Framework/src/Rendering/Metal/Shaders")
  set(shader_project "${CMAKE_CURRENT_BINARY_DIR}/ShaderProject")
  file(COPY "${shader_source}/" DESTINATION "${shader_project}")
  file(READ "${shader_source}/CMakeLists.txt" shader_rules)
  string(REPLACE [=[set(compiled_shaders_framework ${compiled_shaders_framework} ${output_air_file})]=] "" shader_rules "${shader_rules}")
  file(WRITE "${shader_project}/CMakeLists.txt" "${shader_rules}")
  file(MAKE_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/Shaders/Intermediates")
  add_subdirectory("${shader_project}" Shaders)
endif()
