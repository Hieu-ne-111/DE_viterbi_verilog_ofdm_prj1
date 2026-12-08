# Quartus Prime 23.1: quartus_stp -t ofdm_jtag.tcl run ofdm_tx.txt ofdm_rx.txt
# TX file: one 32-bit hexadecimal packed soft metric per line.
# RX file: one decoded 0/1 per line. FPGA processes 50 bits / 60 soft words per block.
# run reads TX_length.txt, then TX_frame002.txt, etc.; it trims padding on RX.
# Without a length file, run retains the legacy single-block behavior.
# Optional environment: OFDM_INFO_BITS, OFDM_INSTANCE, OFDM_HARDWARE, OFDM_DEVICE.
# OFDM_INFO_BITS must match FPGA parameters (and RAM sizes).
package require ::quartus::jtag
set info_bits 50
set instance 0
if {[info exists ::env(OFDM_INFO_BITS)]} {set info_bits $::env(OFDM_INFO_BITS)}
if {[info exists ::env(OFDM_INSTANCE)]} {set instance $::env(OFDM_INSTANCE)}
if {![string is integer -strict $info_bits] || $info_bits < 1} {error "Invalid OFDM_INFO_BITS"}
if {![string is integer -strict $instance] || $instance < 0} {error "Invalid OFDM_INSTANCE"}
set sample_count [expr {(($info_bits + 6 + 4)/5)*5}]
set current_ir -1
proc select_ir {ir} {
    global instance current_ir
    if {$current_ir != $ir} {
        device_virtual_ir_shift -instance_index $instance -ir_value $ir -no_captured_ir_value
        set current_ir $ir
    }
}
proc xfer {ir word} {
    global instance
    select_ir $ir
    set raw [device_virtual_dr_shift -instance_index $instance -length 32 -dr_value [format %08X [expr {$word & 0xFFFFFFFF}]] -value_in_hex]
    set raw [string trim $raw]
    if {![regexp -nocase {^(0x)?[0-9a-f]{1,8}$} $raw]} {error "Unexpected DR response: $raw"}
    regsub -nocase {^0x} $raw {} raw
    scan $raw %x value
    return [expr {$value & 0xFFFFFFFF}]
}
proc status {} {
    set s [xfer 3 0]
    if {(($s >> 24) & 255) != 165} {error "Bad JTAG signature: [format %08X $s]. Check instance/IP/bitstream/reset."}
    return $s
}
proc wait_ack {{allow_error 0}} {
    for {set i 0} {$i < 200} {incr i} {
        set s [status]
        if {($s & 1) == 0} {
            if {!$allow_error && ($s & 8)} {error "FPGA reported error (status [format %08X $s])"}
            return $s
        }
        after 5
    }
    error "JTAG command timeout"
}
proc show_status {} {
    set s [status]
    puts [format "STATUS %08X: pending=%d busy=%d done=%d error=%d" $s [expr {$s&1}] [expr {($s>>1)&1}] [expr {($s>>2)&1}] [expr {($s>>3)&1}]]
}
proc load_samples {path} {
    global sample_count
    set f [open $path r]
    set raw [read $f]
    close $f
    set words {}
    set line_no 0
    foreach line [split $raw \n] {
        incr line_no
        set line [string trim [lindex [split $line #] 0]]
        if {$line eq ""} {continue}
        if {![regexp -nocase {^(0x)?[0-9a-f]{1,8}$} $line]} {error "Line $line_no: expected 32-bit hexadecimal soft metric"}
        scan $line %x word
        if {$word < 0 || $word > 0xFFFFFFFF} {error "Line $line_no: word out of 32-bit range"}
        lappend words [expr {$word & 0xFFFFFFFF}]
    }
    if {[llength $words] != $sample_count} {error "Expected $sample_count complex samples; found [llength $words]"}
    return $words
}
proc send_samples {path} {
    set words [load_samples $path]
    set s [wait_ack 1]
    if {$s & 2} {error "FPGA is busy"}
    xfer 3 1
    wait_ack
    set count 0
    foreach word $words {
        xfer 1 $word
        wait_ack
        incr count
        if {$count % 10 == 0} {puts "Wrote $count soft words"}
    }
    puts "WRITE complete: $count soft words"
}
proc start_processing {} {
    set s [wait_ack]
    if {$s & 2} {error "FPGA is already busy"}
    xfer 3 2
    wait_ack
    puts "START accepted"
}
proc wait_done {} {
    set deadline [expr {[clock milliseconds]+30000}]
    while {[clock milliseconds] < $deadline} {
        set s [status]
        if {$s & 8} {error "FPGA processing error"}
        if {($s & 4) && !($s & 3)} {puts "DONE"; return}
        after 20
    }
    error "Processing timeout: check FFT pipeline drain, Viterbi, clocks and controller"
}
proc read_decoded_bits {} {
    global info_bits
    set s [wait_ack]
    if {!($s & 4) || ($s & 2)} {error "Result not ready"}
    set bits {}
    for {set addr 0} {$addr < $info_bits} {incr addr} {
        xfer 2 [expr {0x80000000 | $addr}]
        wait_ack
        set b [xfer 2 0]
        if {$b != 0 && $b != 1} {error "Invalid decoded bit at address $addr: $b"}
        lappend bits $b
    }
    return $bits
}
proc write_bits {path bits} {
    set f [open $path w]
    puts $f [join $bits \n]
    close $f
    puts "READ complete: [llength $bits] bits -> $path"
}
proc read_bits {path} {
    write_bits $path [read_decoded_bits]
}
proc run_frames {tx_path rx_path} {
    global info_bits sample_count
    set length_path "[file rootname $tx_path]_length.txt"
    if {[file exists $length_path]} {
        if {$info_bits != 50 || $sample_count != 60} {
            error "OFDM.m frame files require FPGA/JTAG configuration of 50 bits and 60 soft words per block"
        }
        set f [open $length_path r]
        set original_bits [string trim [read $f]]
        close $f
        if {![regexp {^[1-9][0-9]*$} $original_bits]} {
            error "Invalid original bit count in $length_path"
        }
        set frame_count [expr {($original_bits + $info_bits - 1) / $info_bits}]
    } else {
        set original_bits $info_bits
        set frame_count 1
    }
    set tx_files [list $tx_path]
    for {set frame 2} {$frame <= $frame_count} {incr frame} {
        lappend tx_files [format "%s_frame%03d%s" \
            [file rootname $tx_path] $frame [file extension $tx_path]]
    }
    # Check every block before sending the first one to the FPGA.
    foreach path $tx_files {load_samples $path}
    set decoded {}
    set frame 0
    foreach path $tx_files {
        incr frame
        puts "FRAME $frame/$frame_count: $path"
        send_samples $path
        start_processing
        wait_done
        lappend decoded {*}[read_decoded_bits]
    }
    write_bits $rx_path [lrange $decoded 0 [expr {$original_bits - 1}]]
    puts "Trimmed [expr {$frame_count*$info_bits-$original_bits}] padding bits"
}
proc connect {} {
    set matches {}
    foreach hw [get_hardware_names] {
        if {[info exists ::env(OFDM_HARDWARE)] && $hw ne $::env(OFDM_HARDWARE)} {continue}
        if {![info exists ::env(OFDM_HARDWARE)] &&
            ![string match -nocase *USB-Blaster* $hw] &&
            ![string match -nocase *DE-SoC* $hw]} {continue}
        foreach dev [get_device_names -hardware_name $hw] {
            if {[info exists ::env(OFDM_DEVICE)]} {
                if {$dev ne $::env(OFDM_DEVICE)} {continue}
            } elseif {![string match -nocase *5CSXFC6D6* $dev] &&
                      ![string match -nocase *5CSEBA6* $dev] && ![string match -nocase *10M50* $dev]} {continue}
            lappend matches [list $hw $dev]
        }
    }
    if {[llength $matches] != 1} {error "Expected one supported DE10-Standard or DE10-Lite JTAG device; found $matches. Set OFDM_HARDWARE/OFDM_DEVICE to the exact Quartus names if needed."}
    lassign [lindex $matches 0] hw dev
    puts "Hardware: $hw; Device: $dev"
    open_device -hardware_name $hw -device_name $dev
}
proc main {args} {
    set mode [lindex $args 0]
    switch -- $mode {
        run {if {[llength $args] != 3} {error "run TX.txt RX.txt"}; run_frames [lindex $args 1] [lindex $args 2]}
        send {if {[llength $args] != 2} {error "send TX.txt"}; send_samples [lindex $args 1]}
        start {if {[llength $args] != 1} {error "start"}; start_processing; wait_done}
        read {if {[llength $args] != 2} {error "read RX.txt"}; read_bits [lindex $args 1]}
        status {if {[llength $args] != 1} {error "status"}; show_status}
        default {error "Usage: quartus_stp -t ofdm_jtag.tcl run TX.txt RX.txt | send TX.txt | start | read RX.txt | status"}
    }
}
# Set OFDM_JTAG_LIBRARY_ONLY=1 to source procedures in a local mock test.
if {![info exists ::env(OFDM_JTAG_LIBRARY_ONLY)]} {
    set opened 0
    set locked 0
    set rc [catch {
        connect
        set opened 1
        device_lock -timeout 10000
        set locked 1
        main {*}$argv
    } msg]
    if {$locked} {catch {select_ir 0}; catch {device_unlock}}
    if {$opened} {catch {close_device}}
    if {$rc} {puts stderr "ERROR: $msg"; exit 1}
}
