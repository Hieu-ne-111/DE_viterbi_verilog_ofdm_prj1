function stats = OFDM(bit_str, output_path, cfg)
% OFDM + VINASAT-2 + repetition x8 + soft output for FPGA Viterbi.
% Data is split into 50-bit FPGA blocks; the final block is zero-padded.
% OFDM()                                  : default 50 alternating bits
% OFDM('interactive')                     : input bits/channel from CMD
% OFDM(bit_str, 'ofdm_tx.txt')             : default channel parameters
% OFDM(bit_str, 'ofdm_tx.txt', cfg)        : override channel fields
% Output: 60 HEX words per FPGA block, low 6 bits = [soft_I(3) soft_Q(3)].
% For multiple blocks: output_path is block 1, then *_frame002.txt, etc.
% Decode each file separately, concatenate the 50-bit results, then keep
% only the original number of input bits (discard zero padding).
% *_length.txt stores the original bit count for ofdm_jtag.tcl run.
% Default RX uses FFT64, with FFT8 available for comparison.
% Keep existing FPGA interface, encoder taps and soft mapping unchanged.
% No Viterbi decoding on PC. Optional cfg.seed makes AWGN repeatable.
% Optional cfg.rx_fft_size = 8 or 64 (default).
% cfg.soft_scale: 'packet_peak' (single-block default, legacy) or
% 'block_rms' (multi-block default; one shared I/Q scale per block).

    if nargin < 1 || isempty(bit_str)
        bit_str = repmat('01', 1, 25);
    end
    if nargin < 2 || isempty(output_path)
        output_path = 'ofdm_tx.txt';
    end
    if nargin < 3 || isempty(cfg)
        cfg = struct();
    end
    if exist('OCTAVE_VERSION', 'builtin'), pkg load signal; end

    %% 1. NHAP THONG SO KENH TRUYEN
    names = {'rain_loss_up','atmos_loss_up','pol_mismatch_up', ...
             'rain_loss_down','atmos_loss_down','pol_mismatch_down'};
    defaults = [18.5, 1.5, 8, 2, 0.5, 2];
    limits = [40, 5, 45, 40, 5, 45];
    if strcmp(bit_str, 'interactive')
        while true
            bit_str = strtrim(input('Nhap chuoi bit 0/1 do dai bat ky (Enter = mau 50 bit): ', 's'));
            if isempty(bit_str), bit_str = repmat('01',1,25); end
            if all(bit_str=='0' | bit_str=='1'), break; end
            fprintf('Can nhap chuoi bit 0/1 khong rong.\n');
        end
        fprintf('\n--- UPLINK ---\n');
        cfg.rain_loss_up = read_value('Suy hao mua (dB)',18.5,0,40);
        cfg.atmos_loss_up = read_value('Suy hao khi quyen (dB)',1.5,0,5);
        cfg.pol_mismatch_up = read_value('Goc lech phan cuc (do)',8,0,45);
        fprintf('\n--- DOWNLINK ---\n');
        cfg.rain_loss_down = read_value('Suy hao mua (dB)',2,0,40);
        cfg.atmos_loss_down = read_value('Suy hao khi quyen (dB)',0.5,0,5);
        cfg.pol_mismatch_down = read_value('Goc lech phan cuc (do)',2,0,45);
    end
    if ~isstruct(cfg) || ~isscalar(cfg), error('cfg must be a scalar struct'); end
    for k = 1:numel(names)
        if ~isfield(cfg,names{k}), cfg.(names{k}) = defaults(k); end
        v = cfg.(names{k});
        if ~isnumeric(v) || ~isscalar(v) || ~isreal(v) || ~isfinite(v) || v<0 || v>limits(k)
            error('Invalid channel parameter: %s',names{k});
        end
    end
    bit_str = char(bit_str(:).');
    if isempty(bit_str) || any(bit_str ~= '0' & bit_str ~= '1')
        error('bit_str must contain a nonempty sequence of 0 or 1');
    end
    if ~isfield(cfg,'rx_fft_size'), cfg.rx_fft_size = 64; end
    if ~isscalar(cfg.rx_fft_size) || ~ismember(cfg.rx_fft_size,[8 64])
        error('cfg.rx_fft_size must be 8 or 64');
    end
    if isfield(cfg,'seed') && ~isempty(cfg.seed)
        if ~isnumeric(cfg.seed) || ~isscalar(cfg.seed) || ~isreal(cfg.seed) || ...
                ~isfinite(cfg.seed) || cfg.seed < 0 || cfg.seed ~= floor(cfg.seed)
            error('cfg.seed must be a nonnegative integer');
        end
        rng(cfg.seed,'twister');
    end
    L_max = 8;

    %% 2. THONG SO DIA LY VA VE TINH

    c = 299792458;
    k_B = 1.380649e-23;

    Re = 6371;
    H_geo = 35786;
    R_orbit = Re + H_geo;

    lon_sat = 131.8;

    f_up = 14.0e9;
    f_down = 11.2e9;

    % Tram phat Lao Cai
    lat0 = 22.501274;
    lon0 = 103.626136;

    % Tram thu Que Duong
    lat_rx = 21 + 5/60;
    lon_rx = 105 + 41/60;


    %% 3. KHOANG CACH VA FSPL

    % Uplink
    cos_g_up = cos(deg2rad(lat0)) * ...
               cos(deg2rad(lon_sat-lon0));

    d_up = sqrt(Re^2 + R_orbit^2 ...
                - 2*Re*R_orbit*cos_g_up);

    FSPL_up = 20*log10(d_up*1000) ...
            + 20*log10(f_up) - 147.55;

    % Downlink
    cos_g_down = cos(deg2rad(lat_rx)) * ...
                 cos(deg2rad(lon_sat-lon_rx));

    d_down = sqrt(Re^2 + R_orbit^2 ...
                  - 2*Re*R_orbit*cos_g_down);

    FSPL_down = 20*log10(d_down*1000) ...
              + 20*log10(f_down) - 147.55;


    %% 4. TRE LAN TRUYEN

    delay_up = d_up*1000/c;

    delay_down = d_down*1000/c;

    delay_total = delay_up + delay_down;


    %% 5. DOC DAY BIT VA MA HOA CHAP
    data_orig = double(bit_str-'0');
    orig_len = numel(data_orig);
    info_bits_per_block = 50;
    num_blocks = ceil(orig_len/info_bits_per_block);
    padding_bits = num_blocks*info_bits_per_block-orig_len;
    bit_blocks = reshape([data_orig zeros(1,padding_bits)], ...
                         info_bits_per_block,num_blocks);

    K = 7;
    % Giu dung tap encoder cua ban FPGA dang kiem thu.
    % Khong tu y doi sang poly2trellis(7,[171 133]).
    % Mat na truc tiep cua 2 tap hien tai la 171 va 153 (octal).
    coded_bits_per_block = 2*(info_bits_per_block+K-1);
    words_per_block = ceil(coded_bits_per_block/2/5)*5;
    symbols_per_block = words_per_block/5;
    encoded = zeros(1,coded_bits_per_block*num_blocks);
    data = zeros(1,2*words_per_block*num_blocks);
    for block = 1:num_blocks
        coded_block = conv_encode_fpga_legacy([bit_blocks(:,block).' zeros(1,K-1)]);
        code_start = (block-1)*coded_bits_per_block+1;
        data_start = (block-1)*2*words_per_block+1;
        encoded(code_start:code_start+coded_bits_per_block-1) = coded_block;
        data(data_start:data_start+coded_bits_per_block-1) = coded_block;
    end
    coded_len = numel(encoded);
    num_frames = symbols_per_block*num_blocks;
    coded_indices = zeros(1,coded_len);
    for block = 1:num_blocks
        code_start = (block-1)*coded_bits_per_block+1;
        data_start = (block-1)*2*words_per_block+1;
        coded_indices(code_start:code_start+coded_bits_per_block-1) = ...
            data_start:data_start+coded_bits_per_block-1;
    end
    assert(coded_bits_per_block==112 && words_per_block==60);

    %% 6. DIEU CHE QPSK VA OFDM



    for frame = 1:num_frames

        frame_bits = data( ...
            (frame-1)*10+1 : frame*10);

        data_arr = reshape(frame_bits,2,5).';

        % QPSK Mapping
        S = (2*data_arr(:,1)-1) ...
          + 1j*(2*data_arr(:,2)-1);

        % Subcarrier Mapping
        X = zeros(8,1);

        X(2:6) = S;

        % IFFT
        y = ifft(X);

        % Noi suy 8 lan
        y_interp = interpft(y,64);

        % Them CP
        incp = y_interp(end-15:end);

        y_cp_in = [incp; y_interp];

        % Khoi tao bo nho mot lan truoc khi luu
        if frame == 1
            y_cp_in_all = zeros(num_frames*80,1);
        end

        idx = (frame-1)*80+1;
        y_cp_in_all(idx:idx+79) = y_cp_in;

    end


    %% 7. DIEU CHE OFDM LEN SONG MANG

    Fs = 64000;
    f = 20000;

    n = (0:numel(y_cp_in_all)-1).';
    t = n/Fs;

    co = cos(2*pi*f*t);
    si = sin(2*pi*f*t);

    ofdm_ideal = real(y_cp_in_all).*co ...
               - imag(y_cp_in_all).*si;


    %% 8. THONG SO GIA DINH CUA HE THONG
    % Khong phai thong so da xac minh cua VINASAT-2

    Pt_dBW = 10;

    % Do loi anten Uplink
    Gt_ground_dBi = 35;
    Gr_sat_dBi = 30;

    % Do loi anten Downlink
    Gt_sat_dBi = 35;
    Gr_ground_dBi = 40;

    % Do loi transponder
    G_transponder_dB = 110;

    % Nhiet do nhieu he thong
    T_sat = 500;
    T_ground = 300;

    % Bang thong danh nghia
    B = 12000;


    %% 9. SUY HAO UPLINK

    rain_loss_up = cfg.rain_loss_up;

    atmos_loss_up = cfg.atmos_loss_up;

    pol_mismatch_up = cfg.pol_mismatch_up;

    pol_loss_up = -20*log10( ...
        cos(deg2rad(pol_mismatch_up)));

    L_extra_up = rain_loss_up ...
               + atmos_loss_up ...
               + pol_loss_up;

    L_up = FSPL_up + L_extra_up;


    %% 10. SUY HAO DOWNLINK

    rain_loss_down = cfg.rain_loss_down;

    atmos_loss_down = cfg.atmos_loss_down;

    pol_mismatch_down = cfg.pol_mismatch_down;

    pol_loss_down = -20*log10( ...
        cos(deg2rad(pol_mismatch_down)));

    L_extra_down = rain_loss_down ...
                 + atmos_loss_down ...
                 + pol_loss_down;

    L_down = FSPL_down + L_extra_down;


    %% 11. LINK BUDGET

    % Cong suat thu tai ve tinh
    Pr_sat_dBW = Pt_dBW ...
               + Gt_ground_dBi ...
               + Gr_sat_dBi ...
               - L_up;

    % Cong suat tin hieu phat lai
    Pt_sat_dBW = Pr_sat_dBW ...
               + G_transponder_dB;

    % Cong suat thu tai Que Duong
    Pr_ground_dBW = Pt_sat_dBW ...
                  + Gt_sat_dBi ...
                  + Gr_ground_dBi ...
                  - L_down;

    % Chuyen sang Watt
    Pt = 10^(Pt_dBW/10);

    Pr_sat = 10^(Pr_sat_dBW/10);

    Pr_ground = 10^(Pr_ground_dBW/10);


    %% 12. HE SO TRUYEN BIEN DO

    % Chuan hoa cong suat, tham chieu 1 Ohm
    P_original = mean(abs(ofdm_ideal).^2);

    tx_scale = sqrt(Pt/P_original);

    signal_tx = ofdm_ideal*tx_scale;

    % He so bien do Uplink
    a_up = 10^((Gt_ground_dBi ...
              + Gr_sat_dBi ...
              - L_up)/20);

    % He so khu ech dai transponder
    a_transponder = 10^(G_transponder_dB/20);

    % He so bien do Downlink
    a_down = 10^((Gt_sat_dBi ...
                + Gr_ground_dBi ...
                - L_down)/20);

    % Kenh tham chieu khong suy hao bo sung
    a_up_clear = 10^((Gt_ground_dBi ...
                    + Gr_sat_dBi ...
                    - FSPL_up)/20);

    a_down_clear = 10^((Gt_sat_dBi ...
                      + Gr_ground_dBi ...
                      - FSPL_down)/20);

    a_clear = a_up_clear ...
            * a_transponder ...
            * a_down_clear;

    a_total = a_up ...
            * a_transponder ...
            * a_down;

    residual_att = a_total/a_clear;


    %% 13. CONG SUAT NHIEU VA SNR

    Pn_up = k_B*T_sat*B;

    Pn_down = k_B*T_ground*B;

    SNR_up = Pr_sat/Pn_up;

    SNR_down = Pr_ground/Pn_down;

    SNR_total = 1/(1/SNR_up+1/SNR_down);

    SNR_up_dB = 10*log10(SNR_up);

    SNR_down_dB = 10*log10(SNR_down);

    SNR_total_dB = 10*log10(SNR_total);


    %% 14. TX REPETITION VA AWGN HAI CHANG
    % Moi cot la mot lan phat toan bo goi OFDM.
    % Giu nguyen cong suat cua tung lan phat.
    tx_repeated = repmat(signal_tx(:), 1, L_max);
    B_noise_sim = Fs/2;
    Pn_up_sim = k_B*T_sat*B_noise_sim;
    Pn_down_sim = k_B*T_ground*B_noise_sim;
    noise_up = sqrt(Pn_up_sim)*randn(size(tx_repeated));
    noise_down = sqrt(Pn_down_sim)*randn(size(tx_repeated));

    %% 15. KENH TRUYEN HAI CHANG (giu nguyen)
    signal_sat_clean = a_up*tx_repeated;
    signal_sat_rx = signal_sat_clean + noise_up;
    signal_sat_tx = a_transponder*signal_sat_rx;
    signal_ground_clean = a_down*a_transponder*signal_sat_clean;
    signal_ground_rx = a_down*signal_sat_tx + noise_down;
    reference_scale = tx_scale*a_clear;
    rx = signal_ground_rx/reference_scale;
    rx_clean = signal_ground_clean(:,1)/reference_scale;

    %% 16. TRE LAN TRUYEN VA DONG BO LY TUONG
    N_delay_total = round(delay_up*Fs)+round(delay_down*Fs);
    % Tre chung cua chuoi phat lien tiep; gia thiet biet moc dong bo.
    signal_delayed = [zeros(N_delay_total,1); rx(:)];
    signal_aligned = signal_delayed(N_delay_total+1:end);
    rx_matrix = reshape(signal_aligned, length(signal_tx), L_max);

    %% 17. HA TAN I/Q VA LOC THONG THAP
    % Giu xu ly lien tuc, nhu ban FPGA da kiem thu.
    % Moi goi 960 mau = 300 chu ky song mang nen co/si lap dung pha.
    co_all = repmat(co,L_max,1);
    si_all = repmat(si,L_max,1);

    I_mix = 2*signal_aligned.*co_all;
    Q_mix = -2*signal_aligned.*si_all;

    I_rx = octave_lowpass(I_mix,6000,Fs);
    Q_rx = octave_lowpass(Q_mix,6000,Fs);

    OFDM_rx = I_rx + 1j*Q_rx;

    %% 18. BO CP, FFT VA TRICH XUAT SONG MANG CON
    % Moi cot la 60 symbol cua mot lan phat, dung thu tu bit ma chap.
    % FFT64 dung toan bo 64 mau, tranh bo mau va alias nhieu cua FFT8.
    % Van giu nguyen IFFT8 + interpft o TX va giao tiep FPGA 60 word.
    symbols_rx = extract_symbols(OFDM_rx,num_frames,L_max,cfg.rx_fft_size);

    % Kiem tra front-end bang tin hieu thu khong nhieu, cung suy hao.
    clean_passband = signal_ground_clean(:)/reference_scale;
    I_clean = octave_lowpass(2*clean_passband.*co_all,6000,Fs);
    Q_clean = octave_lowpass(-2*clean_passband.*si_all,6000,Fs);
    symbols_clean = extract_symbols(I_clean+1j*Q_clean, ...
                                    num_frames,L_max,cfg.rx_fft_size);
    clean_bits = hard_demapping(mean(symbols_clean,2));
    err_clean = sum(clean_bits(coded_indices)~=encoded);
    if err_clean ~= 0
        warning('RX khong nhieu van sai bit: kiem tra front-end.');
    end

    %% 19. REPETITION COMBINING X8
    % So sanh tren cung mot goi va cung cac mau nhieu: L=1,2,4,8.
    L_list = [1 2 4 8];
    errors = zeros(size(L_list));
    BER_list = zeros(size(L_list));
    for i = 1:numel(L_list)
        L = L_list(i);
        combined = mean(symbols_rx(:,1:L),2);
        hard_bits = hard_demapping(combined);
        errors(i) = sum(hard_bits(coded_indices)~=encoded);
        BER_list(i) = errors(i)/coded_len;
    end
    % Chi xuat ket qua L=8, tuong thich FPGA dang dung.
    combined = mean(symbols_rx,2);
    err_coded = errors(end);
    BER_coded = BER_list(end);

    %% 20. SOFT QUANTIZER VA DONG GOI HEX CHO FPGA
    % Khong thay doi quy uoc soft 3 bit cua ban FPGA dang dung.
    if ~isfield(cfg,'soft_scale')
        if num_blocks == 1
            cfg.soft_scale = 'packet_peak';
        else
            cfg.soft_scale = 'block_rms';
        end
    end
    switch cfg.soft_scale
        case 'packet_peak'
            soft_i = quantize_soft(real(combined));
            soft_q = quantize_soft(imag(combined));
        case 'block_rms'
            % The RTL interprets levels 0..3 as confidence weights 0..3.
            % Round to the nearest weight. Use one gain for I and Q, computed
            % only from the non-padding symbols of this FPGA block.
            blocks = reshape(combined,words_per_block,[]);
            used = blocks(1:coded_bits_per_block/2,:);
            scale = sqrt(mean(abs(used).^2,1)/2);
            scale(scale == 0) = 1;
            scaled = bsxfun(@rdivide,blocks,scale);
            soft_i = pack_confidence(real(scaled(:)));
            soft_q = pack_confidence(imag(scaled(:)));
        otherwise
            error('Unknown cfg.soft_scale: %s',cfg.soft_scale);
    end
    packed = bitshift(uint32(soft_i),3) + uint32(soft_q);
    assert(numel(packed)==words_per_block*num_blocks && all(packed<=63));

    [folder,base,ext] = fileparts(output_path);
    tx_files = cell(1,num_blocks);
    for block = 1:num_blocks
        if block == 1
            tx_files{block} = output_path;
        else
            tx_files{block} = fullfile(folder, ...
                sprintf('%s_frame%03d%s',base,block,ext));
        end
        f_out = fopen(tx_files{block},'w');
        if f_out < 0, error('Cannot open output file: %s',tx_files{block}); end
        first_word = (block-1)*words_per_block+1;
        for k = first_word:first_word+words_per_block-1
            fprintf(f_out,'%08X\n',packed(k));
        end
        fclose(f_out);
    end

    if isempty(folder), bits_file = 'bits_original.txt';
    else, bits_file = fullfile(folder,'bits_original.txt'); end
    f_out = fopen(bits_file,'w');
    if f_out < 0, error('Cannot open reference file: %s',bits_file); end
    fprintf(f_out,'%s\n',bit_str);
    fclose(f_out);

    length_file = fullfile(folder,sprintf('%s_length.txt',base));
    f_out = fopen(length_file,'w');
    if f_out < 0, error('Cannot open length file: %s',length_file); end
    fprintf(f_out,'%d\n',orig_len);
    fclose(f_out);

    %% 21. THONG SO KENH TRUYEN VA KET QUA
    noise_total = signal_ground_rx - signal_ground_clean;
    P_signal_measured = mean(abs(signal_ground_clean(:)).^2);
    P_noise_measured = mean(abs(noise_total(:)).^2);
    SNR_measured = 10*log10(P_signal_measured/P_noise_measured);

    rx_combined = mean(rx_matrix,2);
    SNR_combined = 10*log10(mean(abs(rx_clean).^2)/ ...
                              mean(abs(rx_combined-rx_clean).^2));

    fprintf('\n--- UPLINK ---\n');
    fprintf('Khoang cach       : %.2f km\n',d_up);
    fprintf('FSPL              : %.2f dB\n',FSPL_up);
    fprintf('Suy hao mua       : %.2f dB\n',rain_loss_up);
    fprintf('Suy hao khi quyen : %.2f dB\n',atmos_loss_up);
    fprintf('Suy hao phan cuc  : %.4f dB\n',pol_loss_up);
    fprintf('Tong suy hao      : %.2f dB\n',L_up);
    fprintf('Cong suat thu     : %.2f dBW\n',Pr_sat_dBW);
    fprintf('SNR (B=12 kHz)    : %.2f dB\n',SNR_up_dB);
    fprintf('Tre lan truyen    : %.3f ms\n',delay_up*1000);

    fprintf('\n--- TRANSPONDER ---\n');
    fprintf('Do loi            : %.2f dB\n',G_transponder_dB);
    fprintf('Cong suat phat lai: %.2f dBW\n',Pt_sat_dBW);

    fprintf('\n--- DOWNLINK ---\n');
    fprintf('Khoang cach       : %.2f km\n',d_down);
    fprintf('FSPL              : %.2f dB\n',FSPL_down);
    fprintf('Suy hao mua       : %.2f dB\n',rain_loss_down);
    fprintf('Suy hao khi quyen : %.2f dB\n',atmos_loss_down);
    fprintf('Suy hao phan cuc  : %.4f dB\n',pol_loss_down);
    fprintf('Tong suy hao      : %.2f dB\n',L_down);
    fprintf('Cong suat thu     : %.2f dBW\n',Pr_ground_dBW);
    fprintf('SNR (B=12 kHz)    : %.2f dB\n',SNR_down_dB);
    fprintf('Tre lan truyen    : %.3f ms\n',delay_down*1000);

    fprintf('\n--- TOAN TUYEN ---\n');
    fprintf('SNR tong (B=12 kHz)       : %.2f dB\n',SNR_total_dB);
    fprintf('Tre tong                  : %.3f ms\n',delay_total*1000);
    fprintf('Bien do tuong doi con lai : %.2f %%\n',100*residual_att);
    fprintf('SNR do (B=Fs/2)           : %.2f dB\n',SNR_measured);
    fprintf('SNR sau combining x8      : %.2f dB (mien passband)\n',SNR_combined);
    fprintf('Bit goc: %s\n',bit_str);
    fprintf('Bit thong tin: %d | Khoi FPGA: %d | Padding bit: %d\n', ...
            orig_len,num_blocks,padding_bits);
    fprintf('FEC: %d bit | Padding OFDM: %d bit\n', ...
            coded_len,num_blocks*(2*words_per_block-coded_bits_per_block));
    fprintf('Frame OFDM: %d | Repetition: %d | Mau phat: %d\n', ...
            num_frames,L_max,numel(tx_repeated));
    fprintf('FFT RX: %d | BER coded khong nhieu: %d/%d\n', ...
            cfg.rx_fft_size,err_clean,coded_len);
    fprintf(' L | Loi bit FEC | BER coded truoc Viterbi (%%)\n');
    for i = 1:numel(L_list)
        fprintf('%2d | %3d/%d     | %.2f\n', ...
                L_list(i),errors(i),coded_len,100*BER_list(i));
    end
    fprintf('BER coded truoc Viterbi: %d/%d = %.2f %%\n', ...
            err_coded,coded_len,100*BER_coded);
    for block = 1:num_blocks
        fprintf('Block %d/%d: %d soft words -> %s\n', ...
                block,num_blocks,words_per_block,tx_files{block});
    end
    fprintf('Reference bits -> %s\n',bits_file);
    fprintf('Original length -> %s\n',length_file);
    fprintf('Ghep %d x 50 bit FPGA, giu %d bit dau; bo %d bit dem cuoi.\n', ...
            num_blocks,orig_len,padding_bits);
    fprintf('BER sau Viterbi: tinh tu 50 bit FPGA tra ve.\n');

    stats = struct('soft_scale',cfg.soft_scale,'BER_coded',BER_coded,'SNR_measured_dB',SNR_measured, ...
                   'SNR_combined_dB',SNR_combined,'SNR_total_dB',SNR_total_dB, ...
                   'delay_total_s',delay_total,'residual_att',residual_att, ...
                   'coded_bits',encoded,'packed',packed, ...
                   'rx_fft_size',cfg.rx_fft_size,'L_list',L_list, ...
                   'BER_coded_list',BER_list,'coded_errors',errors, ...
                   'clean_coded_errors',err_clean,'combined_symbols',combined, ...
                   'original_bit_count',orig_len,'padding_bits',padding_bits, ...
                   'frame_count',num_blocks,'tx_files',{tx_files}, ...
                   'length_file',length_file);
end

function symbols = extract_symbols(z,num_frames,L_max,fft_size)
    frames = reshape(z,80,num_frames*L_max);
    useful = frames(17:80,:);
    if fft_size == 8
        Y = fft(useful(1:8:end,:),8,1);
        S = Y(2:6,:);
    else
        Y = fft(useful,64,1);
        % interpft chia bin Nyquist cua IFFT8 (bin 5) thanh +4 va -4.
        % Sau FFT64: bin 5 va 61 la hai nua, bin 62 la tan so -3.
        % Chia 8 de giu thang bien do nhu FFT8.
        S = [Y(2:4,:); Y(5,:)+Y(61,:); Y(62,:)]/8;
    end
    symbols = reshape(S,5*num_frames,L_max);
end

function bits = hard_demapping(symbols)
    bits = reshape([real(symbols)>0,imag(symbols)>0].',1,[]);
end

function coded = conv_encode_fpga_legacy(bits)
    state = 0; coded = zeros(1, 2*length(bits));
    for k = 1:length(bits)
        state = bitand(bitshift(state,1)+bits(k),127);
        coded(2*k-1) = mod(sum(bitget(state,[1 4 5 6 7])),2);
        coded(2*k)   = mod(sum(bitget(state,[1 2 4 6 7])),2);
    end
end

function q = quantize_soft(x)
    peak = max(abs(x));
    if peak == 0, peak = 1; end
    a = min(abs(x)/peak, 1);
    level = min(floor(a*4), 3);
    q = zeros(size(x), 'uint32');
    neg = x < 0;
    q(neg) = uint32(level(neg));
    q(~neg) = uint32(7-level(~neg));
end

function q = pack_confidence(x)
    q = uint32(min(round(2*abs(x)),3));
    positive = x >= 0;
    q(positive) = 7-q(positive);
end

function y = octave_lowpass(x, fpass, fs)
    [b,a] = butter(4, fpass/(fs/2));
    y = filtfilt(b,a,x);
end

function v = read_value(label, default_value, lo, hi)
    while true
        raw = strtrim(input(sprintf('%s [%g]: ', label, default_value), 's'));
        if isempty(raw)
            v = default_value;
            return;
        end
        v = str2double(raw);
        if isfinite(v) && isreal(v) && v >= lo && v <= hi
            return;
        end
        fprintf('Nhap gia tri tu %g den %g.\n', lo, hi);
    end
end

