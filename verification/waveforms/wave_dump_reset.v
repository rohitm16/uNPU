// Non-invasive VCD capture wrapper for tb_top_reset_propagation (compiled alongside canonical RTL & original TB)
module wave_dump_reset;
    initial begin
        $dumpfile("npu_reset_wave.vcd");
        $dumpvars(0, tb_top_reset_propagation);
    end
endmodule
