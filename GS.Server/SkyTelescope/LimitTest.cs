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
using System.Diagnostics;
using System.Threading;

namespace GS.Server.SkyTelescope
{
    /// <summary>The mount as far as a limit test needs it, app axis positions in degrees</summary>
    public interface ILimitTestMount
    {
        double AxisX { get; }
        double Altitude { get; }
        bool Tracking { get; set; }
        bool LimitAlarm { get; }
        /// <summary>On the way to a park position or parked</summary>
        bool Parking { get; }
        bool Parked { get; }
        /// <summary>Returns when the mount has arrived</summary>
        void Slew(double axisX, double axisY);
    }

    /// <summary>
    /// Where a test of one limit starts: just before the limit, so that tracking reaches it in under a minute or so.
    /// Northern hemisphere, German equatorial only.
    /// </summary>
    public struct LimitTestPlan
    {
        private const double Lead = 0.15;

        public bool IsHorizon { get; private set; }
        public double StartX { get; private set; }
        public double StartY { get; private set; }
        /// <summary>Primary axis position or altitude at the limit</summary>
        public double Limit { get; private set; }

        public static LimitTestPlan Meridian(double degreesPast)
        {
            // Counterweight down, looking at declination 20 from the side that tracks into the limit
            return new LimitTestPlan { Limit = 180 + degreesPast, StartX = 180 + degreesPast - Lead, StartY = 160 };
        }

        /// <returns>null if a target on the celestial equator never gets to this altitude</returns>
        public static LimitTestPlan? Horizon(double altitude, double latitude)
        {
            var cosine = Math.Sin((altitude + Lead) * Math.PI / 180) / Math.Cos(latitude * Math.PI / 180);
            if (!(Math.Abs(cosine) < 0.99)) { return null; }
            return new LimitTestPlan { IsHorizon = true, Limit = altitude, StartX = Math.Acos(cosine) * 180 / Math.PI, StartY = 0 };
        }

        /// <summary>Degrees left until the limit, negative past it</summary>
        public double Left(ILimitTestMount mount) => IsHorizon ? mount.Altitude - Limit : Limit - mount.AxisX;
    }

    public enum LimitTestOutcome
    {
        Stopped,
        Parked,
        /// <summary>The warning came on and the mount kept tracking</summary>
        WarnedOnly,
        /// <summary>The mount went past the limit although it should have stopped</summary>
        Missed,
        Interrupted
    }

    /// <summary>
    /// Tracks a mount into one of its limits and reports what really happened. The limit itself is the one in SkyServer,
    /// this only watches. Meant for the simulator.
    /// </summary>
    public static class LimitTest
    {
        private const double TooFar = 0.5;

        /// <param name="position">Degrees past the meridian or altitude where it stopped, parked or was given up</param>
        public static LimitTestOutcome Run(ILimitTestMount mount, LimitTestPlan plan, bool warnOnly, CancellationToken token,
            out double position, int pollMilliseconds = 200, int timeoutSeconds = 300)
        {
            position = double.NaN;
            mount.Tracking = false;
            mount.Slew(plan.StartX, plan.StartY);
            if (token.IsCancellationRequested || Math.Abs(mount.AxisX - plan.StartX) > TooFar || plan.Left(mount) <= 0)
            {
                return LimitTestOutcome.Interrupted;
            }

            mount.Tracking = true;
            var left = plan.Left(mount);
            var clock = Stopwatch.StartNew();
            try
            {
                while (clock.Elapsed.TotalSeconds < timeoutSeconds)
                {
                    if (token.WaitHandle.WaitOne(pollMilliseconds)) { return LimitTestOutcome.Interrupted; }

                    // Read tracking first: parking moves the mount away at once, so its position only counts while it tracks
                    var tracking = mount.Tracking;
                    var parking = mount.Parking;
                    if (tracking && !parking)
                    {
                        left = plan.Left(mount);
                        position = Position(plan, left);
                        if (warnOnly && mount.LimitAlarm && left < -0.02) { return LimitTestOutcome.WarnedOnly; }
                        if (left < -TooFar) { return LimitTestOutcome.Missed; }
                        continue;
                    }

                    // Turning tracking off comes just before parking starts
                    for (var i = 0; i < 10 && !parking; i++)
                    {
                        if (token.WaitHandle.WaitOne(pollMilliseconds)) { return LimitTestOutcome.Interrupted; }
                        parking = mount.Parking;
                    }
                    if (left > 0.05) { return LimitTestOutcome.Interrupted; }
                    if (!parking)
                    {
                        position = Position(plan, plan.Left(mount));
                        return LimitTestOutcome.Stopped;
                    }
                    while (!mount.Parked && clock.Elapsed.TotalSeconds < timeoutSeconds)
                    {
                        if (token.WaitHandle.WaitOne(pollMilliseconds)) { return LimitTestOutcome.Interrupted; }
                        if (!mount.Parking) { return LimitTestOutcome.Interrupted; }
                    }
                    return mount.Parked ? LimitTestOutcome.Parked : LimitTestOutcome.Interrupted;
                }
                return LimitTestOutcome.Interrupted;
            }
            finally
            {
                if (mount.Tracking) { mount.Tracking = false; }
            }
        }

        private static double Position(LimitTestPlan plan, double left) => plan.IsHorizon ? plan.Limit + left : plan.Limit - left - 180;
    }
}
