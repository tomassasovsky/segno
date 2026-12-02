/* engine_fx_lx_delay_tables.inc — the Looper X 1.0.2 tables Air::WZ::FinalDelay
 * and its strips read (SEG-121). Included by engine_fx_lx_delay.c only. */

/* The note values in eighths (ParameterInfoDelayTime, 20 entries, count 19):
 * 1/32 1/16T 1/32D 1/16 1/8T 1/16D 1/8 1/4T 1/8D 1/4 2/4T 1/4D 2/4 5/8 3/4
 * 7/8 4/4 5/4 6/4 8/4. A time is samples per beat x 0.5 x the entry. */
static const float LE_LX_DLY_NOTE8[20] = {
    0.25f, 0.333333343f, 0.375f, 0.5f, 0.666666687f, 0.75f, 1.0f,
    1.33333337f, 1.5f, 2.0f, 2.66666675f, 3.0f, 4.0f, 5.0f, 6.0f, 7.0f,
    8.0f, 10.0f, 12.0f, 16.0f};

/* The Guitar strip's Del Mode: the delay's Ratio, Fdbk Damp, Fdbk Reso and
 * Fdbk Reso Freq for each mode, in the UI's order: DIGI, DIGI L/R, DIGI GRV,
 * DAMPED, DAMPED L/R, DAMPED GRV, RESO LO, RES LO L/R, RES LO GRV, RESO HI,
 * RES HI L/R, RES HI GRV. GRV's ratio is the word 0x3f2aaae3. */
static const float LE_LX_DLY_MODE[12][4] = {
    {0.5f, 1.0f, 0.0f, 0.5f},         {1.0f, 1.0f, 0.0f, 0.5f},
    {0.666670024f, 1.0f, 0.0f, 0.5f}, {0.5f, 0.8f, 0.0f, 0.5f},
    {1.0f, 0.8f, 0.0f, 0.5f},         {0.666670024f, 0.8f, 0.0f, 0.5f},
    {0.5f, 0.8f, 0.6f, 0.5f},         {1.0f, 0.8f, 0.6f, 0.5f},
    {0.666670024f, 0.8f, 0.6f, 0.5f}, {0.5f, 0.8f, 0.6f, 0.7f},
    {1.0f, 0.8f, 0.6f, 0.7f},         {0.666670024f, 0.8f, 0.6f, 0.7f}};
