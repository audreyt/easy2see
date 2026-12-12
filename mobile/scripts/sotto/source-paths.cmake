include_guard(GLOBAL)
# React Native codegen and Skia embed __FILE__. Debug paths also affect ELF
# build IDs before stripping, including AGP's per-checkout .cxx directory.
get_filename_component(repo "${CMAKE_CURRENT_LIST_DIR}/../../.." REALPATH)
add_compile_options(
  "-ffile-prefix-map=${repo}=."
  "-ffile-prefix-map=${CMAKE_BINARY_DIR}=./build"
  "-fdebug-compilation-dir=."
)
# ThinLTO salts Reanimated's local symbol names with the module path before
# the linker hashes the symbol table for the build ID.
if(PROJECT_NAME STREQUAL "Reanimated")
  add_compile_options(-fno-lto)
endif()
