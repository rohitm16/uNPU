// Non-invasive VCD capture wrapper for tb_unpu_top (compiled alongside canonical RTL & original TB)
module wave_dump_system;
    initial begin
        $dumpfile("npu_system_wave.vcd");
        $dumpvars(0, tb_unpu_top);
    end
endmodule
