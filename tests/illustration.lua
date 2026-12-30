-- Deliberately isolated illustration. Never merge these values into live data.
local data = {
    source = {kind="victron_mcp",timestamp=1798633920,latest_value_at="2026-12-30T12:32:00Z"},
    site = {id=1,name="Home installation"},
    states = {system_state="ESS", battery_state="Charging"},
    today = {fetched=1798633920, updated_at="2026-12-30T12:32:00Z",
             solar_kwh=42.6, consumed_kwh=17.8, from_grid_kwh=1.2, to_grid_kwh=18.4},
    metrics = {}
}
for k,v in pairs({
    pv_power_w=8400,pv_dc_w=5200,pv_ac_w=3200,
    battery_soc_percent=86,battery_power_w=1200,battery_voltage_v=53.2,battery_current_a=22.6,
    grid_power_w=-4800,grid_voltage_v=230,grid_current_a=20.9,grid_frequency_hz=50,
    ac_loads_w=2400,ac_input_w=0,ac_output_w=2400
}) do data.metrics[k] = {value=v,quality="available"} end
return data
