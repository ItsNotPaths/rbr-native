package front_end

// The system libraries SDL's static library needs on Windows (vendor/sdl3/CMakeLists.txt, its base link dependency).
@(require)
foreign import sdl_system {"system:kernel32.lib", "system:user32.lib", "system:gdi32.lib", "system:winmm.lib", "system:imm32.lib", "system:ole32.lib", "system:oleaut32.lib", "system:version.lib", "system:uuid.lib", "system:advapi32.lib", "system:setupapi.lib", "system:shell32.lib", "system:cfgmgr32.lib"}
