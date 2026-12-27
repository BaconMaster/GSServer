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

namespace GS.Server.SkyTelescope
{
    /// <summary>
    /// What happens next if a German equatorial mount keeps tracking
    /// </summary>
    public enum LimitOutcome
    {
        /// <summary>Nothing within the next 12 hours</summary>
        None,
        /// <summary>A limit is reached but it is set to warn only</summary>
        Warn,
        /// <summary>A limit is reached and tracking stops</summary>
        StopTracking,
        /// <summary>A limit is reached and the mount parks</summary>
        Park,
        /// <summary>The target sets and no horizon limit is set to act on it</summary>
        Sets
    }

    /// <summary>
    /// Limit settings and mount position used for a forecast, angles in degrees
    /// </summary>
    public struct LimitForecastInput
    {
        public double AxisX { get; set; }
        public double AxisY { get; set; }
        public double Latitude { get; set; }
        /// <summary>Tracking rate in arc seconds per second</summary>
        public double TrackingRate { get; set; }
        public double HourAngleLimit { get; set; }
        public double AxisTrackingLimit { get; set; }
        public bool MeridianStop { get; set; }
        public bool MeridianPark { get; set; }
        public double HorizonLimit { get; set; }
        public bool HorizonStop { get; set; }
        public bool HorizonPark { get; set; }
    }

    /// <summary>
    /// Time left until the limits in SkyServer.CheckAxisLimits are reached. It only reads values and never
    /// moves or stops the mount. German equatorial mounts only.
    /// </summary>
    public sealed class LimitForecast
    {
        private static readonly TimeSpan Longest = TimeSpan.FromHours(12);

        /// <summary>Time until the outcome, zero when it is already reached</summary>
        public TimeSpan TimeLeft { get; private set; }
        public LimitOutcome Outcome { get; private set; }
        /// <summary>True if the horizon, not the meridian, comes first</summary>
        public bool IsHorizon { get; private set; }
        /// <summary>Time until the target crosses the meridian, null once it has crossed</summary>
        public TimeSpan? TimeToMeridian { get; private set; }

        public static LimitForecast Create(LimitForecastInput input)
        {
            var forecast = new LimitForecast { Outcome = LimitOutcome.None, TimeLeft = Longest };
            if (double.IsNaN(input.AxisX) || double.IsNaN(input.AxisY) || !(input.TrackingRate > 0)) { return forecast; }

            var south = input.Latitude < 0;
            var throughPole = input.AxisY > 90;
            var degreesPerHour = input.TrackingRate; // arc seconds per second equals degrees per hour

            // The primary axis always increases while tracking, so only the upper limit can be tracked into
            var meridianX = south ? 0.0 : 180.0;
            var meridianActs = input.MeridianStop || input.MeridianPark;
            var past = input.HourAngleLimit + (meridianActs ? input.AxisTrackingLimit : 0);
            var meridianLeft = input.AxisX <= meridianX - 180 - past ? 0 : meridianX + past - input.AxisX;
            var meridianOutcome = input.MeridianPark ? LimitOutcome.Park
                : input.MeridianStop ? LimitOutcome.StopTracking
                : LimitOutcome.Warn;
            forecast.Take(meridianLeft / degreesPerHour, meridianOutcome, false);

            // Counterweight down, looking east: the target still has to cross the meridian
            var lookingEast = throughPole != south;
            var toMeridian = meridianX - input.AxisX;
            if (lookingEast && toMeridian > 0) { forecast.TimeToMeridian = TimeSpan.FromHours(toMeridian / degreesPerHour); }

            // CheckAxisLimits applies the horizon limit on the west looking side only
            if (lookingEast) { return forecast; }

            var hourAngle = NormalizeDegrees(throughPole ? input.AxisX + 180 : input.AxisX);
            var declination = throughPole ? 180 - input.AxisY : input.AxisY;
            if (south) { declination = -declination; }

            var horizonActs = input.HorizonStop || input.HorizonPark;
            var horizonLeft = DegreesUntilAltitude(hourAngle, declination, input.Latitude, horizonActs ? input.HorizonLimit : 0);
            if (horizonLeft == null) { return forecast; }
            var horizonOutcome = input.HorizonPark ? LimitOutcome.Park
                : input.HorizonStop ? LimitOutcome.StopTracking
                : LimitOutcome.Sets;
            forecast.Take(horizonLeft.Value / degreesPerHour, horizonOutcome, true);
            return forecast;
        }

        private void Take(double hours, LimitOutcome outcome, bool isHorizon)
        {
            var time = hours <= 0 ? TimeSpan.Zero : TimeSpan.FromHours(hours);
            if (time >= TimeLeft) { return; }
            TimeLeft = time;
            Outcome = outcome;
            IsHorizon = isHorizon;
        }

        /// <summary>
        /// Hour angle left before the target sinks to an altitude, zero if it is at or below it, null if it never does
        /// </summary>
        private static double? DegreesUntilAltitude(double hourAngle, double declination, double latitude, double altitude)
        {
            var lat = latitude * Math.PI / 180;
            var dec = declination * Math.PI / 180;
            var cosines = Math.Cos(lat) * Math.Cos(dec);
            var needed = Math.Sin(altitude * Math.PI / 180) - Math.Sin(lat) * Math.Sin(dec);
            if (Math.Abs(cosines) < 1e-9) { return needed >= 0 ? 0 : (double?)null; }

            var cosHourAngle = needed / cosines;
            if (cosHourAngle <= -1) { return null; }
            if (cosHourAngle >= 1) { return 0; }
            var setting = Math.Acos(cosHourAngle) * 180 / Math.PI;
            return Math.Abs(hourAngle) >= setting ? 0 : setting - hourAngle;
        }

        private static double NormalizeDegrees(double angle)
        {
            angle %= 360;
            if (angle > 180) { angle -= 360; }
            if (angle <= -180) { angle += 360; }
            return angle;
        }
    }
}
