cmake_minimum_required(VERSION 3.18)
project(HomomorphicFaceMatch LANGUAGES CXX CUDA)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# =================== FETCH NLOHMANN-JSON ===================
include(FetchContent)

FetchContent_Declare(
  nlohmann_json
  GIT_REPOSITORY https://github.com/nlohmann/json.git
  GIT_TAG v3.11.3
)

FetchContent_MakeAvailable(nlohmann_json)

# =================== FIND DEPENDENCIES ===================

# ---- 1. Troy-Nova (Hardcoded paths) ----
set(TROY_INCLUDE "/home/ec2-user/troy-nova/src")
set(TROY_LIBDIR "/home/ec2-user/troy-nova/build/src")

# ✅ THE FIX IS HERE: Add the include path for all targets
include_directories(${TROY_INCLUDE})

find_library(TROY_LIB NAMES troy HINTS ${TROY_LIBDIR})
if(NOT TROY_LIB)
  message(FATAL_ERROR "Could not find Troy-Nova library (libtroy.so) in ${TROY_LIBDIR}")
endif()
message(STATUS "Found Troy-Nova: ${TROY_LIB}")

# ---- 2. LMDB (via pkg-config) ----
find_package(PkgConfig REQUIRED)
pkg_check_modules(LMDB REQUIRED lmdb)
message(STATUS "Found LMDB: ${LMDB_LIBRARIES}")

# ---- 3. Protobuf (via pkg-config) ----
pkg_check_modules(PROTOBUF REQUIRED protobuf)
message(STATUS "Found Protobuf: ${PROTOBUF_LIBRARIES}")

# ---- 4. gRPC (via pkg-config) ----
pkg_check_modules(GRPC REQUIRED grpc++)
message(STATUS "Found gRPC: ${GRPC_LIBRARIES}")

# ---- 5. MongoDB C++ driver ----
find_package(mongocxx REQUIRED)
find_package(bsoncxx REQUIRED)
message(STATUS "Found MongoDB C++ driver")

# ---- 6. libcurl for HTTP requests ----
find_package(CURL REQUIRED)
message(STATUS "Found CURL: ${CURL_LIBRARIES}")

# =================== PROTOBUF CODE GENERATION ===================
find_package(Protobuf REQUIRED)

set(PROTO_GEN_DIR "${CMAKE_CURRENT_BINARY_DIR}/generated")
file(MAKE_DIRECTORY ${PROTO_GEN_DIR})
add_custom_command(
    OUTPUT
        "${PROTO_GEN_DIR}/facematch.pb.cc"
        "${PROTO_GEN_DIR}/facematch.pb.h"
        "${PROTO_GEN_DIR}/facematch.grpc.pb.cc"
        "${PROTO_GEN_DIR}/facematch.grpc.pb.h"
    COMMAND ${Protobuf_PROTOC_EXECUTABLE}
    ARGS
        --grpc_out "${PROTO_GEN_DIR}"
        --cpp_out "${PROTO_GEN_DIR}"
        -I "${CMAKE_CURRENT_SOURCE_DIR}"
        --plugin=protoc-gen-grpc=`which grpc_cpp_plugin`
        "${CMAKE_CURRENT_SOURCE_DIR}/facematch.proto"
    DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/facematch.proto"
)
set(PROTO_GENERATED_SOURCES
    "${PROTO_GEN_DIR}/facematch.pb.cc"
    "${PROTO_GEN_DIR}/facematch.grpc.pb.cc"
)
# Also add the generated directory to the include path
include_directories("${PROTO_GEN_DIR}")

# =================== EXECUTABLE TARGETS ===================

# ---- Service 1: Key Generation Utility ----
add_executable(key_service key_service.cu)
target_link_libraries(key_service PRIVATE ${TROY_LIB})

# ---- Service 2: Data Ingestion Utility ----
add_executable(ingestion_service ingestion_service.cu)
target_link_libraries(ingestion_service PRIVATE ${TROY_LIB} ${LMDB_LIBRARIES})

# ---- Service 3: Secure Search Server ----
# add_executable(search_server search_server.cu ${PROTO_GENERATED_SOURCES})
# set_property(TARGET search_server PROPERTY CUDA_ARCHITECTURES native)
# target_include_directories(search_server PRIVATE ${GRPC_INCLUDE_DIRS} ${PROTOBUF_INCLUDE_DIRS})
# target_link_libraries(search_server PRIVATE
#     ${TROY_LIB}
#     ${LMDB_LIBRARIES}
#     ${GRPC_LIBRARIES} ${PROTOBUF_LIBRARIES}
# )

add_executable(final_server final_server.cu mongodb_operations.cpp ${PROTO_GENERATED_SOURCES})
set_property(TARGET final_server PROPERTY CUDA_ARCHITECTURES native)
target_include_directories(final_server PRIVATE ${GRPC_INCLUDE_DIRS} ${PROTOBUF_INCLUDE_DIRS})
target_link_libraries(final_server PRIVATE
    ${TROY_LIB}
    ${LMDB_LIBRARIES}
    ${GRPC_LIBRARIES} ${PROTOBUF_LIBRARIES}
    nlohmann_json::nlohmann_json
    mongo::mongocxx_shared
    mongo::bsoncxx_shared
    ${CURL_LIBRARIES}
)

# ---- Service 4: Result Decryption Server ----
# add_executable(decryption_server decryption_server.cu ${PROTO_GENERATED_SOURCES})
# set_property(TARGET decryption_server PROPERTY CUDA_ARCHITECTURES native)
# target_include_directories(decryption_server PRIVATE ${GRPC_INCLUDE_DIRS} ${PROTOBUF_INCLUDE_DIRS})
# target_link_libraries(decryption_server PRIVATE
#     ${TROY_LIB}
#     ${GRPC_LIBRARIES} ${PROTOBUF_LIBRARIES}
# )

# ---- Service 5: LMDB Database Cleaning Tool ----
add_executable(clean_db clean_db.cu)
target_link_libraries(clean_db PRIVATE ${TROY_LIB} ${LMDB_LIBRARIES})

# ---- Set RPATH for all targets needing Troy ----
foreach(TARGET_NAME key_service ingestion_service final_server clean_db)
    set_target_properties(${TARGET_NAME} PROPERTIES
        BUILD_RPATH "${TROY_LIBDIR}"
        INSTALL_RPATH "${TROY_LIBDIR}"
    )
endforeach()
