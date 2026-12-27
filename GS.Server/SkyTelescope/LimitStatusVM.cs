/* Copyright(C) 2019-2026 Rob Morgan (robert.morgan.e@gmail.com)

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published
    by the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version.

    This program is distributed in the hope that it will be useful,
    but WITHOUT ANY WARRANTY; without even the implied warranty of
    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
    GNU General Public License for more details.

    You should have received a copy of the GNU General Public License
    along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */
using System;
using System.Windows;
using ASCOM.DeviceInterface;
using GS.Server.Helpers;

namespace GS.Server.SkyTelescope
{
    /// <summary>
    /// What the mount is doing, the time left until a limit and what happens then, in words for the main screen
    /// </summary>
    public sealed class LimitStatusVm : ObservableObject
    {
        private string _state = string.Empty;
        public string State { get => _state; private set => Set(ref _state, value, nameof(State)); }

        private string _headline = string.Empty;
        public string Headline { get => _headline; private set => Set(ref _headline, value, nameof(Headline)); }

        private string _detail = string.Empty;
        public string Detail { get => _detail; private set => Set(ref _detail, value, nameof(Detail)); }

        private string _meridianText = string.Empty;
        public string MeridianText { get => _meridianText; private set => Set(ref _meridianText, value, nameof(MeridianText)); }

        private string _endText = string.Empty;
        public string EndText { get => _endText; private set => Set(ref _endText, value, nameof(EndText)); }

        private bool _showBar;
        public bool ShowBar { get => _showBar; private set => Set(ref _showBar, value, nameof(ShowBar)); }

        private bool _needsAttention;
        /// <summary>The mount is at a limit, or nothing will stop it</summary>
        public bool NeedsAttention { get => _needsAttention; private set => Set(ref _needsAttention, value, nameof(NeedsAttention)); }

        private GridLength _beforeMeridian = new GridLength(1, GridUnitType.Star);
        /// <summary>Share of the bar before the meridian</summary>
        public GridLength BeforeMeridian { get => _beforeMeridian; private set => Set(ref _beforeMeridian, value, nameof(BeforeMeridian)); }

        private GridLength _afterMeridian = new GridLength(0, GridUnitType.Star);
        public GridLength AfterMeridian { get => _afterMeridian; private set => Set(ref _afterMeridian, value, nameof(AfterMeridian)); }

        /// <summary>
        /// Reads the mount state, call on the UI thread
        /// </summary>
        public void Update()
        {
            State = GetState();

            if (!SkySettings.LimitsOn)
            {
                Show(Text("limOff"), Text("limOffDetail"), true);
                return;
            }

            if (SkySettings.AlignmentMode != AlignmentModes.algGermanPolar || !SkyServer.Tracking || SkyServer.IsSlewing)
            {
                Show(SkyServer.LimitAlarm ? Text("limAt") : string.Empty, string.Empty, SkyServer.LimitAlarm);
                return;
            }

            Show(LimitForecast.Create(CurrentInput()));
        }

        /// <summary>
        /// Mount position and limit settings of this moment
        /// </summary>
        internal static LimitForecastInput CurrentInput()
        {
            return new LimitForecastInput
            {
                AxisX = SkyServer.AppAxisX,
                AxisY = SkyServer.AppAxisY,
                Latitude = SkySettings.Latitude,
                TrackingRate = GetTrackingRate(),
                HourAngleLimit = SkySettings.HourAngleLimit,
                AxisTrackingLimit = SkySettings.AxisTrackingLimit,
                MeridianStop = SkySettings.LimitTracking,
                MeridianPark = SkySettings.LimitPark,
                HorizonLimit = SkySettings.AxisHzTrackingLimit,
                HorizonStop = SkySettings.HzLimitTracking,
                HorizonPark = SkySettings.HzLimitPark
            };
        }

        /// <summary>
        /// A forecast in words
        /// </summary>
        internal static void Describe(LimitForecast forecast, string meridianPark, string horizonPark, out string headline, out string detail)
        {
            if (forecast.Outcome == LimitOutcome.None)
            {
                headline = Text("limNone");
                detail = string.Empty;
                return;
            }

            var end = (DateTime.Now + forecast.TimeLeft).ToShortTimeString();
            var reached = forecast.TimeLeft == TimeSpan.Zero;
            var sets = forecast.Outcome == LimitOutcome.Sets;
            switch (forecast.Outcome)
            {
                case LimitOutcome.Park:
                    detail = string.Format(Text("limParks"), end, forecast.IsHorizon ? horizonPark : meridianPark);
                    break;
                case LimitOutcome.StopTracking:
                    detail = string.Format(Text("limStops"), end);
                    break;
                case LimitOutcome.Sets:
                    detail = Text("limNoHorizon");
                    break;
                default:
                    detail = reached ? Text("limWarnNow") : string.Format(Text("limWarns"), end);
                    break;
            }
            headline = reached ? Text(sets ? "limHasSet" : "limAt")
                : string.Format(Text(sets ? "limSetsIn" : "limTimeLeft"), Duration(forecast.TimeLeft));
        }

        private void Show(LimitForecast forecast)
        {
            Describe(forecast, SkySettings.ParkLimitName, SkySettings.ParkHzLimitName, out var headline, out var detail);
            var reached = forecast.TimeLeft == TimeSpan.Zero;
            if (reached || forecast.Outcome == LimitOutcome.None)
            {
                Show(headline, detail, reached);
                return;
            }

            var now = DateTime.Now;
            Show(headline, detail, false);

            var toMeridian = forecast.TimeToMeridian;
            MeridianText = toMeridian == null ? string.Empty
                : string.Format(Text("limMeridian"), (now + toMeridian.Value).ToShortTimeString());
            EndText = (now + forecast.TimeLeft).ToShortTimeString();
            // West looking targets have crossed already and the horizon ends the bar, so it is all one colour
            var before = forecast.IsHorizon ? 1.0
                : toMeridian == null ? 0.0
                : Math.Min(1.0, toMeridian.Value.TotalSeconds / forecast.TimeLeft.TotalSeconds);
            before = Math.Round(before, 3);
            BeforeMeridian = new GridLength(before, GridUnitType.Star);
            AfterMeridian = new GridLength(1 - before, GridUnitType.Star);
            ShowBar = true;
        }

        private void Show(string headline, string detail, bool needsAttention)
        {
            Headline = headline;
            Detail = detail;
            NeedsAttention = needsAttention;
            MeridianText = string.Empty;
            EndText = string.Empty;
            ShowBar = false;
        }

        private static string GetState()
        {
            if (SkyServer.IsSlewing) { return Text("botSlewing"); }
            if (SkyServer.AtPark) { return Text("botParked"); }
            if (SkyServer.Tracking) { return Text("botTracking"); }
            return SkyServer.IsHome ? Text("botHome") : Text("limNotTracking");
        }

        private static double GetTrackingRate()
        {
            switch (SkySettings.TrackingRate)
            {
                case DriveRates.driveSolar: return SkySettings.SolarRate;
                case DriveRates.driveLunar: return SkySettings.LunarRate;
                case DriveRates.driveKing: return SkySettings.KingRate;
                default: return SkySettings.SiderealRate;
            }
        }

        internal static string Duration(TimeSpan time)
        {
            if (time.TotalMinutes < 1) { return Text("limUnderMinute"); }
            return time.TotalHours < 1
                ? string.Format(Text("limMinutes"), time.Minutes)
                : string.Format(Text("limHoursMinutes"), (int)time.TotalHours, time.Minutes);
        }

        private static string Text(string key) => Application.Current.Resources[key]?.ToString() ?? key;

        private void Set<T>(ref T field, T value, string name)
        {
            if (Equals(field, value)) { return; }
            field = value;
            OnPropertyChanged(name);
        }
    }
}
